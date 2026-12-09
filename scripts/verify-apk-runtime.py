#!/usr/bin/env python3
"""Check the compressed runtime contract inside a built Android APK."""
import argparse, json, pathlib, sys
ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "runtime"))
from apk_verify import verify_apk

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", required=True, type=pathlib.Path)
    parser.add_argument("--abi", required=True, choices=("arm64-v8a", "x86_64"))
    args = parser.parse_args()
    print(json.dumps(verify_apk(args.apk, args.abi), sort_keys=True))

if __name__ == "__main__":
    main()
