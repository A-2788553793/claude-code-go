"""Create the self-contained glibc guest filesystem and install manifest."""
from __future__ import annotations
import json, os, pathlib, platform, shutil
from buildlib import ROOT, LOCK, EPOCH, elf, extract, fetch, fresh, log, pack, run, write


def host_arch():
    return {"aarch64": "arm64", "arm64": "arm64", "x86_64": "x64", "amd64": "x64"}.get(platform.machine())


def package_location(name, package="bridge"):
    path = ROOT / "packages" / package / "node_modules" / name
    if not (path / "package.json").is_file():
        raise RuntimeError("PROJECT_DEPENDENCIES_MISSING: run pnpm install --frozen-lockfile --ignore-scripts")
    return path.resolve()


def copy_notices(root):
    dest = root / "usr/share/doc/claude-code-go/npm"
    # Include notices from every installed workspace runtime dependency. No code,
    # credentials, host store paths, source maps or test fixtures are copied.
    for manifest in sorted((ROOT / "node_modules/.pnpm").glob("*/node_modules/*/package.json")) + sorted((ROOT / "node_modules/.pnpm").glob("*/node_modules/@*/*/package.json")):
        data = json.loads(manifest.read_text())
        name = data["name"].replace("/", "__") + "-" + data["version"]
        target = dest / name
        notices = [p for p in manifest.parent.iterdir() if p.is_file() and p.name.lower().startswith(("license", "copying", "notice"))]
        if not notices:
            continue
        target.mkdir(parents=True, exist_ok=True)
        for path in notices:
            shutil.copy2(path, target / path.name)
        write(target / "package.json", json.dumps({k: data[k] for k in ("name", "version", "license", "repository") if k in data}, indent=2) + "\n")


def build_pty(args, root, cache, work):
    abi = LOCK["abis"][args.abi]
    pty_src = fresh(work / "node-pty-source", work)
    headers = fresh(work / "node-headers", work)
    addon = fresh(work / "node-addon-api", work)
    extract(fetch(LOCK["npm"]["node-pty"], cache, args.offline), pty_src, strip=1)
    extract(fetch(LOCK["npm"]["node-addon-api"], cache, args.offline), addon, strip=1)
    extract(fetch(LOCK["nodeHeaders"], cache, args.offline), headers, strip=1)
    cxx = args.cxx or shutil.which(abi["gnu"] + "-g++")
    if not cxx and host_arch() == abi["linux"]:
        cxx = shutil.which("g++")
    if not cxx:
        raise RuntimeError("LINUX_CXX_MISSING: install g++-aarch64-linux-gnu for ARM64 or g++ for x86_64")
    target = root / "opt/claude-code-go/node_modules/node-pty"
    target.mkdir(parents=True, exist_ok=True)
    shutil.copytree(pty_src / "lib", target / "lib", dirs_exist_ok=True)
    # Exclude test code and source maps; keep the exact upstream public runtime.
    for path in (target / "lib").rglob("*"):
        if path.is_file() and (path.name.endswith((".map", ".test.js", ".test.d.ts")) or path.suffix == ".ts"):
            path.unlink()
    shutil.copy2(pty_src / "package.json", target / "package.json")
    shutil.copy2(pty_src / "LICENSE", target / "LICENSE")
    binary = target / "build/Release/pty.node"
    binary.parent.mkdir(parents=True)
    run([cxx, "-shared", "-fPIC", "-O2", "-std=c++17", "-pthread", "-fexceptions",
        "-DNAPI_VERSION=8", "-DNAPI_CPP_EXCEPTIONS", "-DNODE_ADDON_API_CPP_EXCEPTIONS", "-DNODE_GYP_MODULE_NAME=pty",
        "-I" + str(headers / "include/node"), "-I" + str(addon),
        "-ffile-prefix-map=" + str(ROOT) + "=.", "-fdebug-prefix-map=" + str(ROOT) + "=.",
        pty_src / "src/unix/pty.cc", "-o", binary, "-Wl,--build-id=none", "-static-libstdc++", "-static-libgcc", "-lutil"])
    elf(binary, abi["elfMachine"])


def build_bundle(args, root, cache, work):
    esbuild_dir = fresh(work / "esbuild", work)
    host = host_arch()
    if host not in ("x64", "arm64"):
        raise RuntimeError("Unsupported Linux esbuild host")
    extract(fetch(LOCK["npm"]["@esbuild/linux-" + host], cache, args.offline), esbuild_dir, strip=1)
    esbuild = esbuild_dir / "bin/esbuild"
    esbuild.chmod(0o755)
    project = root / "opt/claude-code-go"
    write(project / "package.json", '{"name":"claude-code-go-runtime","type":"module","private":true}\n')
    banner = "import { createRequire as __ccgCreateRequire } from 'node:module'; const require = __ccgCreateRequire(import.meta.url);"
    for package, entry in [("bridge", "main"), ("phone-mcp", "index")]:
        source = ROOT / "packages" / package / "src" / (entry + ".ts")
        out = project / "packages" / package / "dist" / (entry + ".js")
        out.parent.mkdir(parents=True, exist_ok=True)
        run([esbuild, source, "--bundle", "--platform=node", "--target=node24", "--format=esm", "--legal-comments=linked",
            "--external:node-pty", "--external:@anthropic-ai/claude-agent-sdk-*", "--banner:js=" + banner,
            "--metafile=" + str(work / (package + "-bundle-meta.json")), "--outfile=" + str(out)], cwd=ROOT)
    # The Agent SDK may consult these files only for its native auto-discovery;
    # retaining them also preserves its public package's release metadata.
    sdk = package_location("@anthropic-ai/claude-agent-sdk")
    sdk_dest = project / "node_modules/@anthropic-ai/claude-agent-sdk"
    sdk_dest.mkdir(parents=True, exist_ok=True)
    for name in ("manifest.json", "manifest.zst.json", "README.md", "LICENSE.md", "package.json"):
        if (sdk / name).is_file():
            shutil.copy2(sdk / name, sdk_dest / name)
    copy_notices(root)


def prepare_guest(root):
    for name in ("dev", "proc", "sys", "tmp", "run", "root", "workspace", "output", "home/claude", "dev/shm", "usr/local/bin", "etc/ssl/certs"):
        (root / name).mkdir(parents=True, exist_ok=True)
    # Ubuntu base is intentionally small; Node ships Mozilla trust roots.
    # Also expose Node's fixed release trust store to native CLI TLS consumers.
    run(["node", "--input-type=module", "-e", "import{rootCertificates}from'node:tls';import{writeFileSync}from'node:fs';writeFileSync(process.argv[1],rootCertificates.join(String.fromCharCode(10))+String.fromCharCode(10))", root / "etc/ssl/certs/ca-certificates.crt"])
    write(root / "etc/resolv.conf", "nameserver 1.1.1.1\nnameserver 8.8.8.8\noptions timeout:2 attempts:2\n")
    write(root / "etc/hosts", "127.0.0.1 localhost\n::1 localhost\n")
    write(root / "etc/profile.d/claude-code-go.sh", "export PATH=/opt/node/bin:/opt/claude/bin:/usr/local/bin:/usr/bin:/bin\nexport LANG=C.UTF-8\nexport SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt\nexport CLAUDE_EXECUTABLE=/opt/claude/bin/claude\n")
    for name, target in [("node", "/opt/node/bin/node"), ("npm", "/opt/node/bin/npm"), ("npx", "/opt/node/bin/npx"), ("claude", "/opt/claude/bin/claude")]:
        path = root / "usr/local/bin" / name
        if path.exists() or path.is_symlink():
            path.unlink()
        path.symlink_to(target)


def source_notices(args, root, cache):
    doc = root / "usr/share/doc/claude-code-go"
    source = doc / "sources"
    source.mkdir(parents=True, exist_ok=True)
    # Accompany the native executables with complete corresponding upstream
    # source archives and the build recipe; not merely links or an offer.
    for key in ("proot", "talloc", "shmem"):
        archive = fetch(LOCK[key], cache, args.offline)
        shutil.copy2(archive, source / (key + (".zip" if key == "proot" else ".tar.gz")))
    (source / "runtime/lock").mkdir(parents=True)
    (source / "scripts").mkdir()
    for name in ("native_build.py", "payload_build.py", "talloc-android-replace.h", "buildlib.py", "NOTICE.md", "README.md", "runtime-smoke.mjs", "sdk-fixture.mjs", "rename-smoke.mjs"):
        shutil.copy2(ROOT / "runtime" / name, source / "runtime" / name)
    shutil.copy2(ROOT / "runtime/lock/sources.json", source / "runtime/lock/sources.json")
    shutil.copy2(ROOT / "scripts/runtime-build.py", source / "scripts/runtime-build.py")
    shutil.copy2(ROOT / "runtime/NOTICE.md", doc / "NOTICE.md")
    for name in ("runtime-smoke.mjs", "sdk-fixture.mjs", "rename-smoke.mjs"):
        shutil.copy2(ROOT / "runtime" / name, root / "opt/claude-code-go" / name)


def verify_tree(root, abi):
    machine = LOCK["abis"][abi]["elfMachine"]
    for path in ("opt/node/bin/node", "opt/claude/bin/claude", "opt/claude-code-go/node_modules/node-pty/build/Release/pty.node"):
        elf(root / path, machine)
    for path in ("opt/claude-code-go/packages/bridge/dist/main.js", "opt/claude-code-go/packages/phone-mcp/dist/index.js", "etc/ssl/certs/ca-certificates.crt", "usr/share/doc/claude-code-go/sources/proot.zip"):
        if not (root / path).is_file() or not (root / path).stat().st_size:
            raise RuntimeError("PAYLOAD_FILE_MISSING: " + path)
    project = root / "opt/claude-code-go"
    for file in project.rglob("*.js"):
        data = file.read_text(errors="replace")
        # esbuild comments legitimately contain node_modules/.pnpm source labels;
        # only absolute host paths would become runtime dependencies.
        if "/root/.dsh" in data or str(ROOT) in data:
            raise RuntimeError("HOST_PATH_IN_PAYLOAD: " + str(file))


def build_payload(args, cache, work):
    abi = LOCK["abis"][args.abi]
    import subprocess
    actual_node = subprocess.check_output(["node", "--version"], text=True).strip()
    if actual_node != "v" + LOCK["nodeVersion"]:
        raise RuntimeError("HOST_NODE_VERSION_MISMATCH: expected v" + LOCK["nodeVersion"] + ", got " + actual_node)
    root = fresh(work / "rootfs", work)
    extract(fetch(abi["ubuntu"], cache, args.offline), root)
    node = root / "opt/node"
    extract(fetch(abi["node"], cache, args.offline), node, strip=1)
    # Runtime has no native development toolchain; build-time headers are
    # separately digest-pinned. Keep npm/npx, LICENSE and runtime libraries.
    headers = node / "include"
    if headers.is_dir() and not headers.is_symlink() and headers.resolve().parent == node.resolve():
        shutil.rmtree(headers)
    claude = fresh(work / "claude", work)
    extract(fetch(LOCK["npm"]["@anthropic-ai/claude-code-linux-" + abi["linux"]], cache, args.offline), claude, strip=1)
    cli = root / "opt/claude/bin/claude"
    cli.parent.mkdir(parents=True)
    shutil.copy2(claude / "claude", cli)
    cli.chmod(0o755)
    for name in ("LICENSE.md", "README.md", "package.json"):
        if (claude / name).is_file():
            shutil.copy2(claude / name, cli.parent.parent / name)
    build_bundle(args, root, cache, work)
    build_pty(args, root, cache, work)
    prepare_guest(root)
    source_notices(args, root, cache)
    verify_tree(root, args.abi)
    out = args.output_dir / "assets/bootstrap"
    out.mkdir(parents=True, exist_ok=True)
    (out / "runtime.tar.gz").unlink(missing_ok=True)
    archive = pack(root, out / "runtime.payload")
    manifest = {"schemaVersion": 1, "runtimeVersion": LOCK["runtimeVersion"], "abi": args.abi, "archive": archive,
        "entrypoints": {"node": "/opt/node/bin/node", "bridge": "/opt/claude-code-go/packages/bridge/dist/main.js", "claude": "/opt/claude/bin/claude"},
        "proot": {"executable": "libccg_proot.so", "loader": "libccg_loader.so"}}
    write(out / "manifest.json", json.dumps(manifest, indent=2) + "\n")
    log(json.dumps(manifest, indent=2))
    return manifest
