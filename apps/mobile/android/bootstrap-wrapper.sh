#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TARGET="$HERE/gradle/wrapper/gradle-wrapper.jar"
URL=https://raw.githubusercontent.com/gradle/gradle/v9.5.0/gradle/wrapper/gradle-wrapper.jar
SHA=497c8c2a7e5031f6aa847f88104aa80a93532ec32ee17bdb8d1d2f67a194a9c7
if [ ! -f "$TARGET" ]; then curl --fail --location --proto '=https' "$URL" -o "$TARGET"; fi
printf '%s  %s\n' "$SHA" "$TARGET" | sha256sum --check -
