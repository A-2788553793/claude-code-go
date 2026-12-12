"""Build Termux's Android PRoot with the public Android NDK; no host ELF reuse."""
from __future__ import annotations
import json, os, pathlib, platform, re, shlex, shutil, subprocess
from buildlib import ROOT, LOCK, EPOCH, elf, extract, fetch, fresh, log, run, write


def verify_android_interpreter(readelf_output, name):
    parts = readelf_output.split("Requesting program interpreter:", 1)
    interpreter = parts[1].strip().split("]", 1)[0] if len(parts) > 1 else None
    if interpreter and pathlib.PurePosixPath(interpreter).name.startswith("ld-linux"):
        raise RuntimeError("GLIBC_EXECUTOR_IS_NOT_ANDROID: " + name)
    if name == "libccg_proot.so" and interpreter != "/system/bin/linker64":
        raise RuntimeError("ANDROID_INTERPRETER_MISSING: " + name)


def patch_android_ashmem_string_header(proot):
    source_path = proot / "src/extension/ashmem_memfd/ashmem_memfd.c"
    source = source_path.read_text()
    if "#include <string.h>" in source.splitlines():
        return
    anchor = "#include <stdlib.h>\n"
    if source.count(anchor) != 1:
        raise RuntimeError("PROOT_ASHMEM_HEADER_PATCH_FAILED: expected one stdlib include")
    source_path.write_text(source.replace(anchor, anchor + "#include <string.h>\n", 1))


def patch_proot_termination(proot):
    """Make Android Process.destroy() clean up tracees instead of orphaning them."""
    source_path = proot / "src/tracee/event.c"
    source = source_path.read_text()
    # The pinned Termux version intentionally ignores SIGTERM. Android sends
    # SIGTERM, then SIGKILL: killing only the tracer detaches its live tracees.
    # Route SIGTERM through the existing fatal-signal tracee cleanup instead.
    anchor = "\t\tcase SIGQUIT:\n\t\tcase SIGILL:"
    patched = "\t\tcase SIGQUIT:\n\t\tcase SIGTERM:\n\t\tcase SIGILL:"
    if source.count(patched) == 1 and source.count(anchor) == 0:
        return
    if source.count(anchor) != 1 or patched in source:
        raise RuntimeError("PROOT_TERMINATION_PATCH_FAILED: expected one fatal-signal switch")
    source_path.write_text(source.replace(anchor, patched, 1))


def patch_proot_rename_enosys(proot):
    """Reuse the existing renameat fallback when a kernel returns ENOSYS directly."""
    source_path = proot / "src/syscall/exit.c"
    source = source_path.read_text()
    anchor = "\tcase PR_rename:\n\tcase PR_renameat: {\n"
    fallback = (
        "\t\t/* Some Android policies return ENOSYS without delivering SIGSYS.\n"
        "\t\t * Retry only legacy rename via the existing renameat translation.\n"
        "\t\t * The helper restores guest paths; do not replay translated paths. */\n"
        "\t\tif (syscall_number == PR_rename && (int) syscall_result == -ENOSYS) {\n"
        "\t\t\tfix_and_restart_enosys_syscall(tracee);\n"
        "\t\t\treturn;\n"
        "\t\t}\n"
    )
    patched = anchor + fallback
    if source.count(patched) == 1 and source.count(anchor) == 1:
        return
    if source.count(anchor) != 1 or fallback in source:
        raise RuntimeError("PROOT_RENAME_PATCH_FAILED: expected one rename exit handler")
    source_path.write_text(source.replace(anchor, patched, 1))


def patch_x86_64_rename(proot):
    """Use renameat for translated legacy rename, keeping PRoot's saved layout."""
    path = proot / "src/syscall/syscall.c"
    source = path.read_text()
    anchor = "\t\t\tstatus = translate_syscall_enter(tracee);\n\t\t\tsave_current_regs(tracee, MODIFIED);\n"
    replacement = anchor + (
        "\t\t\t/* Keep MODIFIED in rename layout for exit and cwd tracking. */\n"
        "\t\t\tif (status >= 0 && get_sysnum(tracee, ORIGINAL) == PR_rename\n"
        "\t\t\t    && get_sysnum(tracee, CURRENT) == PR_rename) {\n"
        "\t\t\t\tset_sysnum(tracee, PR_renameat);\n"
        "\t\t\t\tpoke_reg(tracee, SYSARG_4, peek_reg(tracee, MODIFIED, SYSARG_2));\n"
        "\t\t\t\tpoke_reg(tracee, SYSARG_3, AT_FDCWD);\n"
        "\t\t\t\tpoke_reg(tracee, SYSARG_2, peek_reg(tracee, MODIFIED, SYSARG_1));\n"
        "\t\t\t\tpoke_reg(tracee, SYSARG_1, AT_FDCWD);\n"
        "\t\t\t}\n"
    )
    header = '#include "syscall/syscall.h"'
    includes = "#include <fcntl.h>\n" + header
    if source.count(anchor) != 1 or source.count(header) != 1:
        raise RuntimeError("PROOT_X86_RENAME_PATCH_FAILED: unexpected syscall entry")
    if replacement in source and includes in source:
        return
    if "PR_renameat" in source or includes in source:
        raise RuntimeError("PROOT_X86_RENAME_PATCH_FAILED: conflicting translation")
    path.write_text(source.replace(header, includes).replace(anchor, replacement))


def build_native(args, cache, work):
    abi = LOCK["abis"][args.abi]
    ndk = pathlib.Path(args.ndk or os.environ.get("ANDROID_NDK_HOME", ""))
    toolchain = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
    cc = toolchain / (abi["ndk"] + "28-clang")
    if not cc.is_file():
        raise RuntimeError("NDK_TOOLCHAIN_MISSING: use --ndk or ANDROID_NDK_HOME (NDK 28.2.13676358, Linux x86_64 host)")
    if platform.machine() not in ("x86_64", "amd64"):
        raise RuntimeError("NDK_HOST_MISMATCH: official Linux NDK requires an x86_64 build host")
    properties = ndk / "source.properties"
    if not properties.is_file() or not re.search(r"Pkg[.]Revision\s*=\s*" + re.escape(LOCK["ndkVersion"]) + r"\s*$", properties.read_text(), re.M):
        raise RuntimeError("NDK_VERSION_MISMATCH: expected " + LOCK["ndkVersion"])
    native = fresh(work / "native", work)
    prefix = native / "prefix"
    (prefix / "include/sys").mkdir(parents=True)
    (prefix / "lib").mkdir()
    proot = native / "proot"
    talloc = native / "talloc"
    shmem = native / "shmem"
    for name, path in [("proot", proot), ("talloc", talloc), ("shmem", shmem)]:
        extract(fetch(LOCK[name], cache, args.offline), path, strip=1)
    patch_android_ashmem_string_header(proot)
    patch_proot_termination(proot)
    if args.abi == "x86_64":
        patch_x86_64_rename(proot)
    else:
        patch_proot_rename_enosys(proot)
    # Fixed ABI capabilities, never configure by executing target programs.
    shutil.copy2(ROOT / "runtime/talloc-android-replace.h", prefix / "include/replace.h")
    shutil.copy2(talloc / "talloc.h", prefix / "include/talloc.h")
    shutil.copy2(shmem / "shm.h", prefix / "include/sys/shm.h")
    common = [str(cc), "-O2", "-fPIC", "-D_GNU_SOURCE", "-D_FILE_OFFSET_BITS=64", "-ffile-prefix-map=" + str(ROOT) + "=.", "-fdebug-prefix-map=" + str(ROOT) + "=."]
    run([*common, "-I" + str(prefix / "include"), "-I" + str(talloc), "-c", talloc / "talloc.c", "-o", native / "talloc.o"])
    run([toolchain / "llvm-ar", "rcsD", prefix / "lib/libtalloc.a", native / "talloc.o"])
    shmem_android_paths = ROOT / "runtime/shmem-android-path.h"
    run([*common, "-std=c11", "-include", shmem_android_paths, "-I" + str(shmem), "-c", shmem / "shmem.c", "-o", native / "shmem.o"])
    run([toolchain / "llvm-ar", "rcsD", prefix / "lib/libandroid-shmem.a", native / "shmem.o"])
    env = os.environ.copy()
    env.update({"CC": str(cc), "LD": str(cc), "AR": str(toolchain / "llvm-ar"),
        "STRIP": str(toolchain / "llvm-strip"), "OBJCOPY": str(toolchain / "llvm-objcopy"), "OBJDUMP": str(toolchain / "llvm-objdump"),
        "GIT": "true", "SOURCE_DATE_EPOCH": str(EPOCH), "PROOT_UNBUNDLE_LOADER": "/__ccg_loader_from_environment__",
        "PROOT_WITH_LIBANDROID_SHMEM": "true", "LOADER_CFLAGS": "-fno-stack-protector",
        "CPPFLAGS": "-DARG_MAX=131072 " + shlex.quote('-DVERSION="' + LOCK["proot"]["version"] + '"') + " -I" + str(prefix / "include"),
        "CFLAGS": "-O2 -fPIE -ffile-prefix-map=" + str(ROOT) + "=. -fdebug-prefix-map=" + str(ROOT) + "=."})
    # Both runtime ABIs are 64-bit-only. Do not build an unusable -m32 loader.
    run(["make", "-C", proot / "src", "-j" + str(args.jobs), "HAS_LOADER_32BIT=", "GIT=true",
        "LDFLAGS=-L" + str(prefix / "lib") + " -pie -Wl,-z,max-page-size=16384 -Wl,-z,noexecstack -Wl,--build-id=none -ltalloc -landroid-shmem -llog -landroid"], env=env)
    out = args.output_dir / "jniLibs" / args.abi
    out.mkdir(parents=True, exist_ok=True)
    report = {}
    for source, name in [(proot / "src/proot", "libccg_proot.so"), (proot / "src/loader/loader", "libccg_loader.so")]:
        dest = out / name
        shutil.copy2(source, dest)
        run([toolchain / "llvm-strip", "--strip-unneeded", dest])
        dest.chmod(0o755)
        report[name] = elf(dest, abi["elfMachine"])
        # Validate the actual ELF program interpreter and reject host dependencies.
        readelf = subprocess.check_output([str(toolchain / "llvm-readelf"), "-h", "-l", "-d", str(dest)], text=True)
        log(readelf)
        verify_android_interpreter(readelf, name)
        needed = set(re.findall(r"Shared library: \[([^\]]+)\]", readelf))
        if not needed <= {"libc.so", "libm.so", "libdl.so", "liblog.so", "libandroid.so"}:
            raise RuntimeError("UNBUNDLED_ANDROID_DEPENDENCY: " + str(sorted(needed)))
    write(work / "native-report.json", json.dumps(report, indent=2) + "\n")
    log("Android native artifacts: " + str(out))
    return report
