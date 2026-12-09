#!/usr/bin/env python3
"""Run offline-build unit checks, optionally validate an emitted payload."""
import argparse, json, pathlib, sys, tarfile, unittest
ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'runtime'))
from buildlib import digest, LOCK

def verify_manifest(path):
    manifest = json.loads(path.read_text())
    assert manifest['schemaVersion'] == 1
    assert manifest['runtimeVersion'] == LOCK['runtimeVersion']
    assert manifest['abi'] in LOCK['abis']
    asset = manifest['archive']['asset']
    assert asset == 'bootstrap/runtime.payload'
    archive = path.parent.parent / asset
    assert digest(archive) == manifest['archive']['sha256']
    assert archive.stat().st_size == manifest['archive']['bytes']
    required = {v.lstrip('/') for v in manifest['entrypoints'].values()}
    regular_bytes = 0
    seen = set()
    with tarfile.open(archive,'r:gz') as tar:
        for member in tar:
            p = pathlib.PurePosixPath(member.name)
            assert not p.is_absolute() and '..' not in p.parts
            assert not member.name.startswith('rootfs/')
            assert member.isfile() or member.isdir() or member.issym()
            assert member.name not in seen, 'duplicate member ' + member.name
            seen.add(member.name)
            if member.isfile(): regular_bytes += member.size
    assert regular_bytes == manifest['archive']['unpackedBytes']
    assert required <= seen
    assert 'opt/claude-code-go/runtime-smoke.mjs' in seen
    print(json.dumps({'manifestVerified':True,'regularBytes':regular_bytes,'entries':len(seen)}))

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=pathlib.Path)
    args=parser.parse_args()
    result=unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.discover(str(ROOT/'runtime/tests')))
    if not result.wasSuccessful(): return 1
    if args.manifest: verify_manifest(args.manifest)
    return 0

if __name__ == '__main__': sys.exit(main())
