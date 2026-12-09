# Offline runtime distribution notices

The APK embeds a versioned Linux guest filesystem. No DSH binary, home directory,
credential store, or DSH package is an input. Downloads occur during the build,
not on the phone's first launch. See lock/sources.json for exact URLs, versions,
SHA-256 / npm SHA-512 integrity values. The repository pnpm-lock.yaml pins the
Bridge and Phone MCP dependency graph.

## Components

- Ubuntu Base 24.04.5 (arm64 or amd64), from Canonical's ubuntu-base release
  directory. Its installed package database and /usr/share/doc copyright files
  remain in the payload. Component licenses vary; see the included copyright
  records. Unmodified root image SHA-256 is pinned.
- Node.js 24.22.1, official Linux binary archive. The complete LICENSE and
  installed npm notices remain in /opt/node. Its Mozilla CA trust roots are
  exported into /etc/ssl/certs/ca-certificates.crt by the same Node release.
- Official Anthropic Claude Code 2.1.337 target Linux/glibc binary. LICENSE.md,
  README.md and package.json accompany the one binary in /opt/claude.
  Claude Code is not relicensed by this project; its own distribution terms
  apply. The Agent SDK is likewise subject to its included upstream notices.
- node-pty 1.1.0, MIT, compiled from the official npm source using a target Linux
  compiler and Node 24.22.1 headers. node-addon-api 7.1.1 is build-time MIT input.
  No host or Android .node binary is copied.
- Termux PRoot 5.1.107.104, GPL-2.0-or-later, from the Termux/proot tagged source.
  talloc 2.5.0 is LGPL-3.0-or-later and libandroid-shmem 0.7 is BSD-3-Clause.
  These source archives, including full license text, are included under
  /usr/share/doc/claude-code-go/sources. That directory also contains the exact
  build recipe and small libc portability header. PRoot uses static talloc and
  static libandroid-shmem; only Android platform libraries remain dynamic.
- esbuild 0.28.1 is a pinned MIT build-time tool; workspace JavaScript licenses
  are preserved through esbuild linked legal comments and individual notices
  in /usr/share/doc/claude-code-go/npm.

## Native execution boundary

PRoot and its freestanding loader are built with the Android NDK. They are APK
native-library entries (libccg_proot.so and libccg_loader.so), extracted by the
Android package manager into nativeLibraryDir, not downloaded to filesDir.
PROOT_LOADER must point to the installed loader. The payload contains Linux
ELFs and is run only through PRoot; copying Ubuntu's proot is not a substitute.
This recipe only enables 64-bit guests, matching the two declared APK ABIs.

The full corresponding PRoot/talloc/shmem source accompanies the APK payload.
Build outputs and source archives should be retained together for distribution.
The source tree's build recipe, toolchain version and source locks are sufficient
to rebuild and relink the executors. Local modifications are limited to the
separate talloc libc configuration header; upstream source is otherwise intact.
