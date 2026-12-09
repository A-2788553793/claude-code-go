#!/usr/bin/env python3
"""Create a source-only release. Runtime state, credentials and build caches are excluded."""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ROOT_FILES = {'README.md', 'LICENSE', 'package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'tsconfig.base.json', '.gitignore', '.env.example'}
TOP_DIRS = {'apps', 'packages', 'docs', 'scripts', '.github'}
SKIP_DIRS = {'node_modules', '.dart_tool', '.gradle', 'build', 'dist', '.state', '.runtime', '.inspection', '.validation', '.git', '__pycache__', '.idea', 'coverage'}
SKIP_FILES = {'local.properties', 'key.properties', '.env', '.flutter-plugins', '.flutter-plugins-dependencies', '.packages', 'GeneratedPluginRegistrant.java'}
SECRET_SUFFIXES = {'.jks', '.keystore', '.pem', '.key'}
ARTIFACT_SUFFIXES = {'.log', '.pyc', '.class', '.apk', '.aab', '.dill', '.snapshot'}

def source_files():
    for path in sorted(ROOT.rglob('*')):
        relative = path.relative_to(ROOT)
        if not path.is_file() or path.is_symlink():
            continue
        if relative.parts[:4] == ('apps', 'mobile', 'test', 'artifacts'):
            continue
        if any(part in SKIP_DIRS for part in relative.parts):
            continue
        if path.name in SKIP_FILES or path.suffix in SECRET_SUFFIXES | ARTIFACT_SUFFIXES or path.name.startswith('.env.') and path.name != '.env.example':
            continue
        if (len(relative.parts) == 1 and path.name in ROOT_FILES) or relative.parts[0] in TOP_DIRS:
            yield path, relative

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', default='/sdcard/Download/DSH-Go/claude-code-go-source-0.1.0.zip')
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
