from __future__ import annotations
import hashlib, json, pathlib, zipfile

EXPECTED_ASSET = "bootstrap/runtime.payload"
OLD_ASSET_PATHS = {"assets/bootstrap/runtime.tar", "assets/bootstrap/runtime.tar.gz"}
CHUNK_SIZE = 1024 * 1024


def verify_apk(apk: pathlib.Path, expected_abi: str) -> dict:
    try:
        with zipfile.ZipFile(apk) as bundle:
            names = bundle.namelist()
            if names.count("assets/bootstrap/manifest.json") != 1:
                raise ValueError("APK_RUNTIME_MANIFEST_ENTRY")
            if any(name in OLD_ASSET_PATHS for name in names):
                raise ValueError("APK_RUNTIME_STALE_ASSET")
            try:
                manifest = json.loads(bundle.read("assets/bootstrap/manifest.json"))
                archive = manifest["archive"]
                abi = manifest["abi"]
                asset = archive["asset"]
                declared_bytes = archive["bytes"]
                declared_hash = archive["sha256"]
            except (KeyError, TypeError, ValueError, json.JSONDecodeError) as error:
                raise ValueError("APK_RUNTIME_MANIFEST_INVALID") from error
            if abi != expected_abi:
                raise ValueError("APK_RUNTIME_ABI_MISMATCH")
            if asset != EXPECTED_ASSET:
                raise ValueError("APK_RUNTIME_ASSET_NAME")
            if type(declared_bytes) is not int or declared_bytes <= 0:
                raise ValueError("APK_RUNTIME_BYTE_COUNT")
            if not isinstance(declared_hash, str) or len(declared_hash) != 64 or any(c not in "0123456789abcdef" for c in declared_hash):
                raise ValueError("APK_RUNTIME_SHA256_FORMAT")
            entry_name = "assets/" + asset
            if names.count(entry_name) != 1:
                raise ValueError("APK_RUNTIME_ASSET_ENTRY")
            info = bundle.getinfo(entry_name)
            if info.file_size != declared_bytes:
                raise ValueError("APK_RUNTIME_ASSET_SIZE")
            digest = hashlib.sha256()
            actual_bytes = 0
            with bundle.open(info) as stream:
                magic = stream.read(2)
                if magic != b"\x1f\x8b":
                    raise ValueError("APK_RUNTIME_GZIP_MAGIC")
                digest.update(magic)
                actual_bytes += len(magic)
                while chunk := stream.read(CHUNK_SIZE):
                    digest.update(chunk)
                    actual_bytes += len(chunk)
            if actual_bytes != declared_bytes:
                raise ValueError("APK_RUNTIME_ASSET_SIZE")
            if digest.hexdigest() != declared_hash:
                raise ValueError("APK_RUNTIME_ASSET_SHA256")
            return {"abi": abi, "asset": entry_name, "bytes": actual_bytes, "sha256": declared_hash}
    except zipfile.BadZipFile as error:
        raise ValueError("APK_RUNTIME_BAD_ZIP") from error
