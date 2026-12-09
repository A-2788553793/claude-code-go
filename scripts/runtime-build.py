#!/usr/bin/env python3
"""Reproducible offline Android runtime. Run --help for build inputs."""
from __future__ import annotations
import argparse, json, os, pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "runtime"))
from buildlib import LOCK
from native_build import build_native
from payload_build import build_payload


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--abi", choices=sorted(LOCK["abis"]), required=True)
    parser.add_argument("--ndk", help="Android NDK directory; defaults to ANDROID_NDK_HOME")
    parser.add_argument("--phase", choices=("all", "native", "payload"), default="all")
    parser.add_argument("--output-dir", type=pathlib.Path, default=ROOT / "apps/mobile/android/app/src/main", help="parent of assets/ and jniLibs/")
    parser.add_argument("--cache", type=pathlib.Path, default=ROOT / "runtime/.cache")
    parser.add_argument("--work-dir", type=pathlib.Path, help="intermediates; default runtime/.work/ABI")
    parser.add_argument("--offline", action="store_true", help="require every verified source in cache")
    parser.add_argument("--cxx", help="Linux/glibc C++ compiler for target node-pty (never NDK clang)")
    parser.add_argument("--jobs", type=int, default=min(os.cpu_count() or 2, 8))
    args = parser.parse_args()
    args.output_dir = args.output_dir.resolve()
    work = (args.work_dir or ROOT / "runtime/.work" / args.abi).resolve()
    work.mkdir(parents=True, exist_ok=True)
    # Fail before expensive downloads when the native toolchain is absent.
    if args.phase in ("all", "native"):
        build_native(args, args.cache.resolve(), work)
    if args.phase in ("all", "payload"):
        build_payload(args, args.cache.resolve(), work)

if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("RUNTIME_BUILD_FAILED: " + str(error), file=sys.stderr)
        sys.exit(1)
