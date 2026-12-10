#!/usr/bin/env python3
"""Regression tests for release include/exclude rules; no user files are touched."""
import importlib.util
import contextlib
import hashlib
import io
import zipfile
from unittest.mock import patch
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location('release_pack', Path(__file__).with_name('package-source.py'))
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class PackageSourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='ccg-package-test-')
        self.original_root = pack.ROOT
        pack.ROOT = Path(self.temp.name)

    def tearDown(self):
        pack.ROOT = self.original_root
        self.temp.cleanup()

    def put(self, path):
        target = pack.ROOT / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text('fixture', encoding='utf-8')
        return target

    def selected(self):
        return {str(relative) for _, relative in pack.source_files()}

    def test_keeps_sources_lockfiles_wrapper_and_intentional_preview(self):
        paths = ['README.md', 'pnpm-lock.yaml', 'apps/mobile/pubspec.lock',
                 'apps/mobile/android/gradle/wrapper/gradle-wrapper.jar',
                 'packages/bridge/src/main.ts', 'docs/mobile-preview.png']
        for path in paths:
            self.put(path)
        self.assertEqual(set(paths), self.selected())

    def test_excludes_state_credentials_and_environment_but_keeps_example(self):
        self.put('.env.example')
        self.put('apps/mobile/.env.example')
        for path in ['.env', 'apps/mobile/.env.production', 'apps/mobile/android/key.properties',
                     'apps/mobile/android/local.properties', 'apps/mobile/release.keystore',
                     'packages/bridge/private.pem', 'packages/bridge/auth.key',
                     'apps/mobile/.state/token', 'apps/mobile/.runtime/secret']:
            self.put(path)
        self.assertEqual({'.env.example', 'apps/mobile/.env.example'}, self.selected())

    def test_excludes_validation_logs_builds_caches_and_bytecode(self):
        for path in ['apps/mobile/.pub-get.log', 'apps/mobile/.validation/compiler.jar',
                     'apps/mobile/test/artifacts/generated-preview.png',
                     'packages/bridge/node_modules/pkg/index.js', 'packages/bridge/dist/main.js',
                     'apps/mobile/build/app.apk', 'apps/mobile/.dart_tool/package_config.json',
                     'apps/mobile/android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
                     'scripts/__pycache__/script.pyc', 'apps/mobile/temp.class',
                     'apps/mobile/coverage/lcov.info', 'apps/mobile/old.apk']:
            self.put(path)
        self.assertEqual(set(), self.selected())

    def test_keeps_runtime_recipes_but_never_embedded_binaries_or_staging(self):
        keep = ['runtime/lock/sources.json', 'runtime/NOTICE.md', 'scripts/runtime-build.py']
        omit = ['runtime/.cache/claude.tar.gz', 'runtime/.work/rootfs/etc/passwd',
                'runtime/out/arm64-v8a/assets/bootstrap/runtime.tar.gz',
                'apps/mobile/android/app/src/main/assets/bootstrap/manifest.json',
                'apps/mobile/android/app/src/main/assets/bootstrap/runtime.tar.gz',
                'apps/mobile/android/app/src/main/jniLibs/arm64-v8a/libccg_proot.so']
        for path in keep + omit:
            self.put(path)
        self.assertEqual(set(keep), self.selected())

    def test_excludes_legacy_runtime_cache_alias(self):
        self.put("runtime/README.md")
        self.put("runtime/cache/proot-source.tar.gz")
        self.put("runtime/cache/unpacked/src/main.c")
        self.assertEqual({"runtime/README.md"}, self.selected())

    def run_pack(self, output):
        with patch('sys.argv', ['package-source.py', '--output', str(output)]), contextlib.redirect_stdout(io.StringIO()):
            pack.main()

    def test_real_archive_namespace_checksum_and_self_exclusion(self):
        self.put('README.md')
        output = pack.ROOT / 'docs' / 'release.zip'
        self.run_pack(output)
        with zipfile.ZipFile(output) as archive:
            self.assertEqual(['claude-code-go/README.md'], archive.namelist())
            self.assertIsNone(archive.testzip())
        checksum = output.with_suffix('.zip.sha256').read_text().split()[0]
        self.assertEqual(hashlib.sha256(output.read_bytes()).hexdigest(), checksum)

    def test_existing_archive_and_checksum_are_preserved(self):
        for existing in ['release.zip', 'release.zip.sha256']:
            with self.subTest(existing=existing):
                path = self.put('docs/' + existing)
                with self.assertRaises(SystemExit):
                    self.run_pack(pack.ROOT / 'docs' / 'release.zip')
                self.assertEqual('fixture', path.read_text())
                path.unlink()

    def test_symlinks_and_unlisted_root_data_are_not_distributed(self):
        target = self.put('unrelated-user-data.txt')
        (pack.ROOT / 'docs').mkdir()
        (pack.ROOT / 'docs' / 'linked.md').symlink_to(target)
        self.assertEqual(set(), self.selected())


if __name__ == '__main__':
    unittest.main()
