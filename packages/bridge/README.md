# Claude Code Go Bridge

Standalone loopback Fastify service. This package does not use the DSH runtime.

## Run

From the repository root, build both TypeScript packages using the parent workspace scripts, then:

~~~sh
export BRIDGE_TOKEN="$(node -p 'require("node:crypto").randomBytes(32).toString("hex")')"
export BRIDGE_STATE_DIR="$HOME/.claude-code-go"
export CLAUDE_EXECUTABLE="/absolute/path/to/claude"
# Optional: confine session creation to this existing directory.
export BRIDGE_WORKSPACE_ROOT="$HOME/workspace"
# Set these to the Android native phone RPC instance.
export PHONE_RPC_URL=http://127.0.0.1:8766/rpc
export PHONE_RPC_TOKEN="YOUR_PHONE_INSTANCE_TOKEN"
pnpm --filter @claude-code-go/bridge start
~~~

Default listener is 127.0.0.1:8765. Every HTTP route (including health) and WebSocket upgrade requires the Bearer bridge token; credentials in URL query parameters are not supported. Browser origins must be loopback. PUT /v1/config supplies the relay credential in memory after each bridge restart; only the public profile is persisted. API-key and Bearer modes clear competing inherited Anthropic credentials, custom headers and provider selectors. Runtime environment is never mutated globally.

The default MCP executable is the absolute sibling package entry ../phone-mcp/dist/index.js, resolved relative to this package module. SDK and CLI use identical stdio server definitions. PHONE_RPC_URL and PHONE_RPC_TOKEN are passed as defined string values only. The CLI config argument references environment variable names, so the phone token does not appear in the process argument list. The selected relay credential is also environment-only.

## Execution lifecycle

- A session has one executor lease, independent of its desktop/CLI presentation. A second message is HTTP 409. Mode transfer waits for query completion or PTY exit; a stop timeout retains the lease and the original mode.
- SDK execution uses the installed official query/Options API. Partial text, final assistant text, tool starts/results, permission requests, final result and errors are persisted as protocol events. The official session_id is captured before SDK-to-CLI resume.
- canUseTool emits approval_request with the full toolName/input. POST approvals returns allow/deny and optional updatedInput to the SDK, including AskUserQuestion answers. Pending requests are denied and removed on interrupt; stale IDs return 404. CLI permissions remain in the interactive terminal.
- New CLI processes receive --session-id with an allocated UUID; subsequent processes use --resume with that UUID. An allocated UUID is not proof that Claude saved a transcript. Switching out before the first CLI turn can yield a resume error; the error status and retained session ID are surfaced with recovery guidance. No silent fallback to an unrelated session occurs.
- Terminal reconnect attaches to the existing process, replays a bounded output-only buffer, and never replays input. An exit closes attached terminal sockets; switching to CLI alone does not start a process until a terminal is attached.
- Graceful bridge shutdown interrupts all leases before releasing its state-directory lock. After abrupt process death, persisted running sessions become error and receive an explicit unknown-executor-state recovery event. Inspect/stop surviving Claude processes before manually resuming; the bridge does not claim to recover an orphan process handle.

## Storage and bounds

Session metadata uses atomic rename; events use append + fsync before publication. Each session retains the most recent 2,000 events by default, with monotonically increasing sequence numbers surviving compaction/restart. Only an incomplete final JSONL record is discarded on restart; other corruption fails startup. Replay gaps are signaled over HTTP and WebSocket. One live bridge owns each state directory.

Public errors, events, terminal output and displayed file text scrub known credentials and secret-shaped object fields. Profile secrets are process-local; state files are mode 0600 and directories mode 0700. Existing Claude-native transcripts remain managed by the official executable and are separate from bridge event storage.

File access is read-only and relative to each session's canonical workspace. Traversal and escaping symlinks are rejected. File-descriptor canonical paths are checked after open on Linux; only regular UTF-8-style text files up to 512 KiB are displayed, binary NUL content is rejected, and directories are capped at 1,000 entries. A WebSocket client over 2 MiB buffered output is disconnected and can replay by sequence. Requests and terminal frames have schema and size limits.

## Verification

~~~sh
pnpm --filter @claude-code-go/bridge build
pnpm --filter @claude-code-go/bridge typecheck
pnpm --filter @claude-code-go/bridge test
~~~

Tests use node:test + tsx, injected SDK iterators and PTY processes, and Fastify HTTP/WebSocket injection. No paid model request or device operation is made. Coverage includes auth/origin, strict Zod validation, secret/env sanitation, scoped paths/symlinks/binary/size limits, durable sequence and incomplete-tail recovery, SDK event mapping, approval allow/deny/interrupt, single-lease switching/resume/new UUID, reconnect and stop timeout.

Build/test success is not relay compatibility, cross-mode history interoperability, Android lifecycle, phone capabilities, or device validation. Those require the plan's CLI/SDK/ARM64/device acceptance matrix. node-pty is dynamically imported and optional: desktop still starts if its native module is unavailable, and CLI attachment reports PTY_UNAVAILABLE.
