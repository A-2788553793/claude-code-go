#!/usr/bin/env python3
"""Create a source-only release. Runtime state, credentials and build caches are excluded."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ROOT_FILES = {'README.md', 'LICENSE', 'package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'tsconfig.base.json', '.gitignore', '.env.example'}
TOP_DIRS = {'apps', 'packages', 'docs', 'scripts', 'runtime', '.github'}
SKIP_DIRS = {'node_modules', '.dart_tool', '.gradle', 'build', 'dist', '.state', '.runtime', '.inspection', '.validation', '.git', '__pycache__', '.idea', 'coverage'}
SKIP_FILES = {'local.properties', 'key.properties', '.env', '.flutter-plugins', '.flutter-plugins-dependencies', '.packages', 'GeneratedPluginRegistrant.java'}
SECRET_SUFFIXES = {'.jks', '.keystore', '.pem', '.key'}
ARTIFACT_SUFFIXES = {'.log', '.pyc', '.class', '.apk', '.aab', '.dill', '.snapshot'}

GENERATED_PREFIXES = (
    ('apps', 'mobile', 'test', 'artifacts'),
    ('apps', 'mobile', 'android', 'app', 'src', 'main', 'assets', 'bootstrap'),
    ('apps', 'mobile', 'android', 'app', 'src', 'main', 'jniLibs'),
    ('runtime', '.cache'), ('runtime', 'cache'), ('runtime', '.work'), ('runtime', 'out'),
)

def generated(parts):
    return any(parts[:len(prefix)] == prefix for prefix in GENERATED_PREFIXES)

def source_files():
    # Prune generated rootfs/dependency trees instead of traversing gigabytes of build data.
    for directory, directories, filenames in os.walk(ROOT, followlinks=False):
        base = Path(directory)
        relative_dir = base.relative_to(ROOT)
        directories[:] = sorted(name for name in directories
            if name not in SKIP_DIRS and not (base / name).is_symlink()
            and not generated((relative_dir / name).parts)
            and (relative_dir.parts or name in TOP_DIRS))
        for name in sorted(filenames):
            path = base / name
            relative = path.relative_to(ROOT)
            if not path.is_file() or path.is_symlink():
                continue
            if name in SKIP_FILES or path.suffix in SECRET_SUFFIXES | ARTIFACT_SUFFIXES or name.startswith('.env.') and name != '.env.example':
                continue
            if (len(relative.parts) == 1 and name in ROOT_FILES) or relative.parts[0] in TOP_DIRS:
                yield path, relative

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', default='/sdcard/Download/DSH-Go/claude-code-go-source-0.2.0.zip')
    args = parser.parse_args()
    output = Path(args.output).expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    checksum = output.with_suffix(output.suffix + '.sha256')
    if output.exists() or checksum.exists():
        raise SystemExit('Output already exists; choose a new filename rather than overwriting a prior delivery')
    count = 0
    with zipfile.ZipFile(output, 'x', zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for source, relative in source_files():
            if source.resolve() in {output, checksum}:
                continue
            archive.write(source, str(Path('claude-code-go') / relative))
            count += 1
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    with checksum.open('x', encoding='utf-8') as handle:
        handle.write(digest + '  ' + output.name + '\n')
    print(json.dumps({'path':str(output),'files':count,'bytes':output.stat().st_size,'sha256':digest,'checksum':str(checksum)},ensure_ascii=False,indent=2))

if __name__ == '__main__':
    main()
