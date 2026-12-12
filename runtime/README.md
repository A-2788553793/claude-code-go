# Self-contained Android runtime

This directory builds a real offline APK payload. It does not bootstrap from DSH
or download private repository content during first launch. All extra download
versions and SHA-256 / npm SHA-512 digests are pinned in lock/sources.json. The
workspace dependency graph comes from the unchanged root pnpm-lock.yaml.

## Build host

Use Ubuntu 24.04 Linux x86_64, Python 3.12+, Node **24.22.1**, pnpm **10.33.1**,
Android NDK **28.2.13676358**. Install and build:

    sudo apt-get install -y g++ g++-aarch64-linux-gnu make python3
    pnpm install --frozen-lockfile --ignore-scripts
    export ANDROID_NDK_HOME="$ANDROID_SDK_ROOT/ndk/28.2.13676358"
    python3 scripts/runtime-build.py --abi arm64-v8a --ndk "$ANDROID_NDK_HOME"
    # Emulator job: use separate workspace or output directory.
    python3 scripts/runtime-build.py --abi x86_64 --ndk "$ANDROID_NDK_HOME"

Output defaults to apps/mobile/android/app/src/main:

- assets/bootstrap/manifest.json and runtime.payload (gzip-compressed tar bytes; the neutral suffix prevents AAPT from stripping .gz, one ABI per APK)
- jniLibs/ABI/libccg_proot.so and libccg_loader.so

Use --output-dir runtime/out/ABI while experimenting. --phase native builds only
Android executors; --phase payload builds only the Linux guest without an NDK.
--offline uses previously verified cache objects. --cxx selects the target
Linux/glibc C++ compiler, never Android clang. Caches live under runtime/.cache;
intermediates under runtime/.work/ABI. Rebuilding removes only that ABI's owned
intermediate subdirectories. No tracked project source or dependency lock changes.

The NDK's prebuilt clang runs on x86_64 Linux. ARM64 Linux hosts can build/execute
the payload phase, but the native phase reports NDK_HOST_MISMATCH rather than
silently substituting Ubuntu binaries. Android executors require CI verification;
a host-only pass is not an Android targetSdk35 pass.

## Execution contract

Tar members are Linux filesystem paths directly (no rootfs/ prefix), with real
files under usr/. Hardlinks are materialized. Symlinks retain guest semantics.
Device nodes/FIFOs are omitted; Android binds /dev and /proc itself. The SHA-256
and bytes fields cover the compressed archive; unpackedBytes is exactly the sum
of regular member sizes. Ownership, mtime, order, gzip timestamp and compiler
path maps are normalized. Downloads are always checked against the fixed lock.

Keep native-library extraction enabled. Execute libccg_proot.so from the actual
nativeLibraryDir, and set PROOT_LOADER to the adjacent libccg_loader.so. These
executables never run from filesDir. Guest entrypoints:

- Node: /opt/node/bin/node
- Bridge: /opt/claude-code-go/packages/bridge/dist/main.js
- Phone MCP: /opt/claude-code-go/packages/phone-mcp/dist/index.js
- Claude: /opt/claude/bin/claude

Set HOME, PATH, LANG=C.UTF-8, CLAUDE_EXECUTABLE, BRIDGE_TOKEN, PHONE_RPC_TOKEN and
ports in the native environment; bind persistent HOME/workspace separately.
CA roots live in /etc/ssl/certs/ca-certificates.crt. A public DNS fallback is
packaged; the native launcher may replace it with Android network DNS.

Claude 2.1.337 is the official native Linux binary, not a Node script. The SDK
launcher must treat it as native. Only one target Claude binary is included.
Bridge/Phone MCP are esbuild bundles. node-pty builds from source against Node24
N-API and target glibc, with static libstdc++/libgcc. ELF architecture checks reject
mismatched .node/CLI/Node artifacts.

## Verification

    python3 scripts/runtime-test.py
    python3 scripts/runtime-test.py --manifest runtime/out/arm64-v8a/assets/bootstrap/manifest.json
    # Inside the installed guest, no credentials required:
    /opt/node/bin/node /opt/claude-code-go/runtime-smoke.mjs

Smoke executes official Claude --version and a real PTY shell, starts the bundled
Bridge, checks authenticated /v1/health HTTP200 with body.ok and HTTP401 without a
token, then sends a turn through Bridge -> bundled Agent SDK -> native Claude ->
synthetic loopback Anthropic SSE server, checks the returned marker, and terminates
Bridge. CCG_SMOKE_ROOT may prefix an extracted root on a matching Linux ABI host,
testing bundles/modules but not Android seccomp or JNI. Build-time Node headers
are excluded from the runtime; npm/npx and notices remain available.

## Source and notices

See NOTICE.md. PRoot, talloc and shmem source archives and all native build recipes
are included under /usr/share/doc/claude-code-go/sources. Rebuild executors from
that directory with scripts/runtime-build.py --phase native, or use this checkout.
The source-only project archive need not include caches or generated APK assets:
all source downloads have fixed public URLs and checked cryptographic digests.

The configured API35 x86_64 emulator instrumentation exercises notification-action
cancellation and retry, offline install/idempotent reinstall, workspace retention,
Bridge health and wrong-token rejection, Activity recreation, Claude --version, and
the bundled Node/PTY/Bridge/SDK fixture. It also requires the authenticated Bridge
to be unreachable after service shutdown and checks same-port RPC restart. The
pinned Termux PRoot ignores SIGTERM by default; our native build adds SIGTERM to
its existing fatal-signal tracee cleanup with a precise, idempotent source patch
that fails on upstream drift. This matches Android Process.destroy without
relying on PID reflection or newer Android APIs. On x86_64 the build translates legacy
rename to renameat after PRoot has resolved both paths and saved the registers
used for current-directory tracking. ARM64 retains the existing ENOSYS fallback. A seven-case
rename probe runs in the bound workspace before Bridge starts, covering replacement,
relative paths, preserved error behavior, symlinks and the current directory.
It does not exercise low-storage
failure or real accessibility/phone actions; those remain device acceptance items. Host
checks do not replace Android runtime testing.
