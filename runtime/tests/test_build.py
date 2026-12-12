from __future__ import annotations
import hashlib, io, json, os, pathlib, struct, sys, tarfile, tempfile, unittest
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from buildlib import LOCK, check_digest, elf, extract, member_path, pack
from native_build import patch_android_ashmem_string_header, patch_proot_termination, patch_proot_rename_enosys, patch_x86_64_rename, verify_android_interpreter

class BuildTests(unittest.TestCase):
    def test_lock_pins_supported_architectures(self):
        self.assertEqual(set(LOCK['abis']), {'arm64-v8a','x86_64'})
        self.assertEqual(LOCK['nodeVersion'], '24.22.1')
        for abi in LOCK['abis'].values():
            for name in ['node','ubuntu']:
                self.assertEqual(len(abi[name]['sha256']), 64)
                self.assertTrue(abi[name]['url'].startswith('https://'))
        self.assertEqual(LOCK['proot']['version'], '5.1.107.104')
        self.assertIn('github.com/termux/proot/', LOCK['proot']['url'])

    def test_android_shmem_uses_private_guest_tmp_fallback(self):
        root = pathlib.Path(__file__).resolve().parents[1]
        header = (root / "shmem-android-path.h").read_text()
        native = (root / "native_build.py").read_text()
        self.assertIn('#define _PATH_TMP "/tmp/"', header)
        self.assertIn('"-include", shmem_android_paths', native)
        self.assertIn("private rootfs", header)

    def test_proot_ashmem_source_gets_string_header_idempotently(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/extension/ashmem_memfd/ashmem_memfd.c"
            source.parent.mkdir(parents=True)
            source.write_text("#include <stdlib.h>\n#include <signal.h>\n")
            patch_android_ashmem_string_header(proot)
            expected = "#include <stdlib.h>\n#include <string.h>\n#include <signal.h>\n"
            self.assertEqual(source.read_text(), expected)
            patch_android_ashmem_string_header(proot)
            self.assertEqual(source.read_text(), expected)

    def test_proot_ashmem_source_patch_requires_known_anchor(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/extension/ashmem_memfd/ashmem_memfd.c"
            source.parent.mkdir(parents=True)
            source.write_text("#include <stdlib.h>\n#include <stdlib.h>\n")
            with self.assertRaisesRegex(RuntimeError, "PROOT_ASHMEM_HEADER_PATCH_FAILED"):
                patch_android_ashmem_string_header(proot)

    def test_proot_sigterm_cleans_up_tracees_idempotently(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/tracee/event.c"
            source.parent.mkdir(parents=True)
            original = "switch (signum) {\n\t\tcase SIGQUIT:\n\t\tcase SIGILL:\n\t\t\tkill_all_tracees2();\n}\n"
            source.write_text(original)
            patch_proot_termination(proot)
            expected = original.replace("case SIGQUIT:\n", "case SIGQUIT:\n\t\tcase SIGTERM:\n")
            self.assertEqual(source.read_text(), expected)
            patch_proot_termination(proot)
            self.assertEqual(source.read_text(), expected)
            self.assertIn("    patch_proot_termination(proot)\n", (pathlib.Path(__file__).resolve().parents[1] / "native_build.py").read_text())

    def test_proot_sigterm_patch_requires_known_signal_switch(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/tracee/event.c"
            source.parent.mkdir(parents=True)
            source.write_text("case SIGQUIT:\ncase SIGILL:\n")
            with self.assertRaisesRegex(RuntimeError, "PROOT_TERMINATION_PATCH_FAILED"):
                patch_proot_termination(proot)

    def test_proot_rename_enosys_fallback_is_idempotent_and_narrow(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/syscall/exit.c"
            source.parent.mkdir(parents=True)
            original = "\tcase PR_rename:\n\tcase PR_renameat: {\n\t\t/* existing handler */\n\t}\n"
            source.write_text(original)
            patch_proot_rename_enosys(proot)
            patched = source.read_text()
            self.assertIn("syscall_number == PR_rename && (int) syscall_result == -ENOSYS", patched)
            self.assertIn("fix_and_restart_enosys_syscall(tracee);\n\t\t\treturn;", patched)
            self.assertIn("/* existing handler */", patched)
            patch_proot_rename_enosys(proot)
            self.assertEqual(source.read_text(), patched)
            native = (pathlib.Path(__file__).resolve().parents[1] / "native_build.py").read_text()
            self.assertIn("    patch_proot_rename_enosys(proot)\n", native)

    def test_proot_rename_patch_rejects_missing_or_duplicate_handlers(self):
        for original in ("unexpected source", "\tcase PR_rename:\n\tcase PR_renameat: {\n" * 2):
            with self.subTest(original=original), tempfile.TemporaryDirectory() as directory:
                proot = pathlib.Path(directory)
                source = proot / "src/syscall/exit.c"
                source.parent.mkdir(parents=True)
                source.write_text(original)
                with self.assertRaisesRegex(RuntimeError, "PROOT_RENAME_PATCH_FAILED"):
                    patch_proot_rename_enosys(proot)
                self.assertEqual(source.read_text(), original)

    def test_x86_rename_preserves_translated_paths_and_rejects_source_drift(self):
        with tempfile.TemporaryDirectory() as directory:
            proot = pathlib.Path(directory)
            source = proot / "src/syscall/syscall.c"
            source.parent.mkdir(parents=True)
            original = ('#include "syscall/syscall.h"\n'
                        '\t\t\tstatus = translate_syscall_enter(tracee);\n'
                        '\t\t\tsave_current_regs(tracee, MODIFIED);\n')
            source.write_text(original)
            patch_x86_64_rename(proot)
            patched = source.read_text()
            self.assertLess(patched.index("save_current_regs"), patched.index("set_sysnum"))
            self.assertIn("status >= 0 && get_sysnum(tracee, ORIGINAL) == PR_rename", patched)
            self.assertIn("get_sysnum(tracee, CURRENT) == PR_rename)", patched)
            self.assertIn("set_sysnum(tracee, PR_renameat)", patched)
            for fd, dest, src in [(1, 2, 1), (3, 4, 2)]:
                self.assertIn(f"SYSARG_{fd}, AT_FDCWD", patched)
                self.assertIn(f"SYSARG_{dest}, peek_reg(tracee, MODIFIED, SYSARG_{src})", patched)
            patch_x86_64_rename(proot)
            self.assertEqual(source.read_text(), patched)
            for bad in ("", original * 2, original + "PR_renameat"):
                source.write_text(bad)
                with self.assertRaisesRegex(RuntimeError, "PROOT_X86_RENAME_PATCH_FAILED"):
                    patch_x86_64_rename(proot)
                self.assertEqual(source.read_text(), bad)

    def test_checksum_rejects_changed_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            p = pathlib.Path(directory)/'source'; p.write_bytes(b'official')
            source = {'sha256':hashlib.sha256(b'official').hexdigest()}
            check_digest(p,source)
            p.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError,'CHECKSUM_MISMATCH'): check_digest(p,source)

    def test_paths_reject_escape(self):
        for name in ['/etc/passwd','../../escape','dir/../escape']:
            with self.assertRaisesRegex(ValueError,'UNSAFE_ARCHIVE_PATH'): member_path(name)
        self.assertEqual(str(member_path('./usr/bin/sh')), 'usr/bin/sh')
        self.assertEqual(str(member_path('package/lib/index.js',1)), 'lib/index.js')

    def test_extract_preserves_guest_symlink_and_skips_devices(self):
        with tempfile.TemporaryDirectory() as directory:
            d = pathlib.Path(directory); archive=d/'input.tar'
            with tarfile.open(archive,'w') as t:
                i=tarfile.TarInfo('usr/bin/sh'); i.size=5; i.mode=0o755; t.addfile(i,io.BytesIO(b'shell'))
                i=tarfile.TarInfo('bin'); i.type=tarfile.SYMTYPE; i.linkname='usr/bin'; t.addfile(i)
                i=tarfile.TarInfo('dev/null'); i.type=tarfile.CHRTYPE; t.addfile(i)
                i=tarfile.TarInfo('usr/bin/bash'); i.type=tarfile.LNKTYPE; i.linkname='usr/bin/sh'; t.addfile(i)
            root=d/'root'; extract(archive,root)
            self.assertEqual(os.readlink(root/'bin'),'usr/bin')
            self.assertEqual((root/'usr/bin/bash').read_bytes(),b'shell')
            self.assertFalse((root/'dev/null').exists())

    def test_reject_preexisting_symlink_parent(self):
        with tempfile.TemporaryDirectory() as directory:
            d=pathlib.Path(directory); root=d/'root'; root.mkdir(); (root/'usr').symlink_to(d)
            archive=d/'input.tar'
            with tarfile.open(archive,'w') as t:
                i=tarfile.TarInfo('usr/escape'); i.size=1; t.addfile(i,io.BytesIO(b'x'))
            with self.assertRaisesRegex(ValueError,'SYMLINK_PARENT'): extract(archive,root)
            self.assertFalse((d/'escape').exists())

    def test_deterministic_tar_and_regular_byte_count(self):
        with tempfile.TemporaryDirectory() as directory:
            d=pathlib.Path(directory); root=d/'root'; (root/'usr').mkdir(parents=True)
            (root/'usr/a').write_bytes(b'abc'); (root/'usr/b').write_bytes(b'hello'); (root/'link').symlink_to('usr/a')
            archive=d/'runtime.payload'; one=pack(root,archive); os.utime(root/'usr/a',(500,500)); two=pack(root,archive)
            self.assertEqual(one,two); self.assertEqual(one['asset'],'bootstrap/runtime.payload'); self.assertEqual(one['unpackedBytes'],8)
            with tarfile.open(archive) as t:
                self.assertFalse(any(n.name.startswith(('rootfs/','/')) for n in t))
                self.assertEqual(sum(n.size for n in t if n.isfile()),8)

    def test_elf_architecture_check(self):
        with tempfile.TemporaryDirectory() as directory:
            p=pathlib.Path(directory)/'test.node'; data=bytearray(64); data[:6]=b'\x7fELF\x02\x01'; struct.pack_into('<H',data,18,183); data.extend(b'/lib/ld-linux-aarch64.so.1'); p.write_bytes(data)
            self.assertEqual(elf(p,183)['bytes'],len(data))
            with self.assertRaisesRegex(ValueError,'ELF_MACHINE_MISMATCH'): elf(p,62)

    def test_android_interpreter_check_reads_pt_interp_only(self):
        android = '[Requesting program interpreter: /system/bin/linker64]'
        verify_android_interpreter(android + '\nUbuntu guest path: /lib/ld-linux-aarch64.so.1', 'libccg_proot.so')
        with self.assertRaisesRegex(RuntimeError, 'GLIBC_EXECUTOR_IS_NOT_ANDROID'):
            verify_android_interpreter('[Requesting program interpreter: /lib64/ld-linux-x86-64.so.2]', 'libccg_proot.so')
        with self.assertRaisesRegex(RuntimeError, 'ANDROID_INTERPRETER_MISSING'):
            verify_android_interpreter('Elf file type is DYN', 'libccg_proot.so')

if __name__ == '__main__': unittest.main()
