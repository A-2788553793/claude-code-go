from __future__ import annotations
import hashlib, json, pathlib, sys, tempfile, unittest, warnings, zipfile
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from apk_verify import verify_apk

class ApkRuntimeTests(unittest.TestCase):
    def make_apk(self, directory, payload=b"\x1f\x8bfixture", declared_hash=None):
        apk = pathlib.Path(directory) / "fixture.apk"
        digest = declared_hash or hashlib.sha256(payload).hexdigest()
        manifest = {"abi": "x86_64", "archive": {"asset": "bootstrap/runtime.payload", "bytes": len(payload), "sha256": digest}}
        with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            bundle.writestr("assets/bootstrap/manifest.json", json.dumps(manifest))
            bundle.writestr("assets/bootstrap/runtime.payload", payload)
        return apk, manifest

    def test_apk_payload_matches_manifest_hash_and_gzip_magic(self):
        with tempfile.TemporaryDirectory() as directory:
            apk, manifest = self.make_apk(directory)
            result = verify_apk(apk, "x86_64")
            self.assertEqual(result["asset"], "assets/bootstrap/runtime.payload")
            self.assertEqual(result["bytes"], manifest["archive"]["bytes"])

    def test_apk_rejects_abi_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            apk, _ = self.make_apk(directory)
            with self.assertRaisesRegex(ValueError, "APK_RUNTIME_ABI_MISMATCH"):
                verify_apk(apk, "arm64-v8a")

    def test_apk_rejects_non_gzip_asset(self):
        with tempfile.TemporaryDirectory() as directory:
            apk, _ = self.make_apk(directory, b"not-gzip")
            with self.assertRaisesRegex(ValueError, "APK_RUNTIME_GZIP_MAGIC"):
                verify_apk(apk, "x86_64")

    def test_apk_rejects_duplicate_manifest_entry(self):
        with tempfile.TemporaryDirectory() as directory:
            apk, _ = self.make_apk(directory)
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                with zipfile.ZipFile(apk, "a") as bundle:
                    bundle.writestr("assets/bootstrap/manifest.json", "{}")
            with self.assertRaisesRegex(ValueError, "APK_RUNTIME_MANIFEST_ENTRY"):
                verify_apk(apk, "x86_64")

    def test_apk_rejects_manifest_hash_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            apk, _ = self.make_apk(directory, declared_hash="0" * 64)
            with self.assertRaisesRegex(ValueError, "APK_RUNTIME_ASSET_SHA256"):
                verify_apk(apk, "x86_64")

    def test_apk_rejects_old_aapt_stripped_asset(self):
        with tempfile.TemporaryDirectory() as directory:
            apk = pathlib.Path(directory) / "old.apk"
            manifest = {"abi": "x86_64", "archive": {"asset": "bootstrap/runtime.tar.gz", "bytes": 10, "sha256": "0" * 64}}
            with zipfile.ZipFile(apk, "w") as bundle:
                bundle.writestr("assets/bootstrap/manifest.json", json.dumps(manifest))
                bundle.writestr("assets/bootstrap/runtime.tar", b"expanded tar")
            with self.assertRaisesRegex(ValueError, "APK_RUNTIME_STALE_ASSET"):
                verify_apk(apk, "x86_64")

if __name__ == "__main__":
    unittest.main()
