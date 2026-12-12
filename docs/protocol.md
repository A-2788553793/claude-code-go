# Claude Code Go protocol v1

Independent implementation. Bridge listens on 127.0.0.1:8765 by default. All /v1 routes and WebSockets except GET /v1/challenge require Authorization: Bearer <BRIDGE_TOKEN> (at least 24 characters). No browser Origin accepted except localhost / 127.0.0.1. JSON errors: {error:{code,message,field?}}; field names the first invalid input for VALIDATION_ERROR. All non-health operations use explicit IDs. Credentials never appear in responses or events.

## HTTP
- GET /v1/challenge?nonce=<16-128 hex> (unauthenticated) -> {proof:hex}. proof = HMAC-SHA256(key=BRIDGE_TOKEN, "claude-code-go-health:"+nonce). Health checks verify it before sending the token.
- GET /v1/health -> {ok:true,version:string,capabilities:{desktop:boolean,cli:boolean,phone:boolean,protocols:string[]}}. phone is true only when PHONE_RPC_URL/TOKEN are set and phone-mcp exists; otherwise the phone MCP server is not registered.
- GET /v1/config -> public profile (no apiKey/authToken).
- PUT /v1/config <- {baseUrl:string,protocol?:"anthropic"|"openai-chat"|"openai-responses",authType:"api-key"|"bearer",credential:string,model:string,smallModel?:string,claudeExecutable?:string,permissionMode?:PermissionMode,localForward?:boolean,confirmPhone?:boolean}; process-local credential (trimmed), public settings persisted. Both flags default to true. Anthropic uses a loopback relay unless localForward is false. OpenAI formats always require translation. baseUrl is stored without trailing "/" or "/v1". OpenAI protocols force authType bearer and run the CLI through a loopback protocol adapter (random port, random token). smallModel (empty = main model) feeds ANTHROPIC_SMALL_FAST_MODEL/ANTHROPIC_DEFAULT_HAIKU_MODEL; on non-official endpoints the Sonnet/Opus aliases follow model.
- GET /v1/sessions -> {sessions:Session[]}
- POST /v1/sessions <- {title?:string,cwd:string,mode:"desktop"|"cli"} -> Session. Without a title, title is "" and autoTitle:true until the first user message sets it.
- PATCH /v1/sessions/:id <- {title?:string,model?:string,permissionMode?:PermissionMode} -> Session
- DELETE /v1/sessions/:id -> {ok:true}. Stops any executor first, then removes the session and its events.
- GET /v1/sessions/:id -> Session
- POST /v1/sessions/:id/messages <- {text:string} -> {accepted:true}. Launch SDK; reject active lease.
- POST /v1/sessions/:id/interrupt -> {ok:true}. Wait for process/query release.
- POST /v1/sessions/:id/mode <- {mode:"desktop"|"cli"} -> Session. Stop current executor before transfer; preserve claudeSessionId. No simultaneous execution.
- POST /v1/sessions/:id/approvals <- {requestId:string,allow:boolean,updatedInput?:object,mode?:"default"|"acceptEdits",feedback?:string} -> {ok:true}. Unknown request is error.
- GET /v1/sessions/:id/events?after=0 -> {events:Event[],latestSeq:number,truncated?:boolean}
- GET /v1/files?sessionId=UUID&path=relative -> {entries?:{name:string,path:string,isDirectory:boolean}[],content?:string,path:string}; workspace-scoped read only.

Session: {id:string,title:string,cwd:string,mode:"desktop"|"cli",status:"idle"|"running"|"error",claudeSessionId?:string,claudeSessionConfirmed?:boolean,autoTitle?:boolean,transcriptOffset?:number,createdAt:string,updatedAt:string}. transcriptOffset is set only while a CLI runs (size of Claude's transcript at launch); when the CLI exits, the turns appended after it are read from <CLAUDE_CONFIG_DIR or ~/.claude>/projects/*/<claudeSessionId>.jsonl and appended as user_message/assistant_message/tool_start/tool_result events with payload source:"cli" (before the idle status event), so the desktop timeline shows CLI turns. A bridge that restarts with transcriptOffset still set imports them at startup. claudeSessionConfirmed=false means the ID is allocated but no turn was saved: executors use --session-id/sessionId instead of --resume, and a CLI that exits non-zero right away without input is relaunched once with the other variant.
Event: {seq:number,sessionId:string,type:string,payload:object,ts:string}. Types: user_message {text,id?} (server-persisted input; reconcile optimistic UI); text_delta {text}; assistant_message {text}; tool_start {id,name,input}; tool_result {id,content,isError?}; approval_request {requestId,toolName,input}; result {text?,costUsd?,isError?}; error {message}; status {status}; terminal_output {data}; terminal_exit {exitCode}; session_updated {session:Session}; system {message}.

## WebSockets
GET /v1/events?sessionId=UUID&after=0 sends Event JSON, including replay. Client must de-duplicate seq and ignore events for obsolete connections. Gap indicated by an ephemeral (not persisted) system event {truncated:true} or reload via HTTP.
GET /v1/sessions/:id/terminal creates/reuses node-pty lease in CLI mode. Client messages {type:"input",data:string} or {type:"resize",cols:int,rows:int}. Server sends {type:"output",data:string} / {type:"exit",exitCode:number}. Process is not duplicated by reconnect; concurrent attaches during startup share one start. Each process emits terminal_start and a socket starting frame. A ready frame follows entry into the alternate screen or a five-second timeout. Before ready, output is live only. Reconnect replays up to 128 terminal_output events from the current process, never input. During startup the bridge handles primary DA queries. A switch to desktop hides shutdown output and tries Ctrl+C twice before SIGTERM and SIGKILL. Manual /exit remains visible. Output is coalesced (~16 ms) into terminal_output events. A CLI with no attached terminal stops after 10 min idle; at most 3 CLIs run at once (longest-idle detached one is stopped first, else CLI_LIMIT). Event and index writes are batched (~200 ms).

## Native Android channels
MethodChannel `dev.claudecodego/native`; EventChannel `dev.claudecodego/events`. Methods:
- capabilities -> {accessibility:boolean,screenshot:boolean,shizuku:boolean,root:boolean,androidApi:int,platform:string}
- openAccessibilitySettings / requestShizuku / requestRoot / requestScreenCapture -> status map
- startRuntime({rootfsPath?,bridgePath?,bridgeToken,port?,nodePath?,prootPath?,phoneRpcToken?,phoneRpcPort?}) -> status map. Legacy/manual host configuration; regular users use the bundled offline installer and startManagedRuntime.
- stopRuntime -> status map
- requestNotificationPermission -> {granted:boolean}. Android 13+ POST_NOTIFICATIONS prompt; true immediately below API 33 or when already granted. Called before installing/starting the managed runtime.
- runtimeStatus -> {running:boolean,state:string,healthy:boolean,message?:string,rpcPort?:int,bootstrap:BootstrapStatus}. running means the actual Bridge child, not a Phone RPC-only service; healthy is true only after the /v1/challenge proof verifies and authenticated /v1/health is ok; the port must be free before the Bridge starts.
- runtimeInstallStatus -> {bootstrap:BootstrapStatus}. Read-only query; does not start or install anything.
- installManagedRuntime -> {bootstrap:BootstrapStatus}. Starts an app-owned foreground offline installation worker and returns immediately; state/progress arrive via events or status.
- cancelRuntimeInstall -> {bootstrap:BootstrapStatus}. Cancels installation; never clears persisted HOME/workspace.
- startManagedRuntime({bridgeToken,phoneRpcToken,port?:8765,phoneRpcPort?:8766}) -> runtime status map. Uses only verified managed paths, starts Phone RPC then Bridge; equivalent requests are idempotent, conflicting live configurations error.

BootstrapStatus: {state:"not_installed"|"checking"|"extracting"|"verifying"|"ready"|"cancelled"|"error",phase:string,message:string,progress:number,bytes:number,totalBytes:number,archiveBytes?:number,unpackedBytes?:number,requiredBytes?:number,availableBytes?:number,installedVersion?:string,errorCode?:string}. progress is in [0,1] for the reported phase; readiness is determined by state, not by progress alone. EventChannel envelopes remain {type,payload}; type="bootstrap" carries BootstrapStatus directly, type="runtime" carries the service status map. App public profiles add managedRuntime/autoStartRuntime (legacy default false); instance tokens remain in secure storage.
- startPhoneRpc({token:string,port?:int}) -> {port:int} (default 8766; loopback only)
- stopPhoneRpc -> {ok:true}
- execute({method:string,params:object,taskId:string,callId:string}) -> native RPC envelope below.

Native phone RPC POST http://127.0.0.1:8766/rpc requires Authorization Bearer PHONE_RPC_TOKEN and Content-Type application/json. Body {taskId:string,callId:string,method:string,params:object}. Reply {ok:boolean,taskId,callId,channel:"accessibility"|"intent"|"projection"|"shizuku"|"root"|"none",result?:object,error?:{code,message}}. Cache per taskId+callId and reject reused IDs with different payloads; never retry an unknown action automatically. Bound request body/time/output limits. MCP tools: phone_capabilities, phone_ui_tree, phone_screenshot, phone_app_list, phone_tap, phone_swipe, phone_input, phone_key, phone_open_app, phone_shell. shell requires explicit channel root/shizuku and user-granted capability.

Screenshot successful result: {base64:string,mimeType:"image/png",width?:int,height?:int}. MCP translates to image content, not text base64.
Tap: {nodeId?:string,x?:number,y?:number}; swipe {x1,y1,x2,y2,durationMs?}; input {nodeId?:string,text:string}; key {key:"back"|"home"|"recents"|"notifications"}; open_app {packageName:string}; shell {command:string,channel:"root"|"shizuku",timeoutMs?:int}. Nodes have generation-bound IDs: old snapshots rejected.

Bridge env: BRIDGE_TOKEN (required), BRIDGE_PORT=8765, BRIDGE_STATE_DIR, BRIDGE_WORKSPACE_ROOT (optional confinement), CLAUDE_EXECUTABLE, PHONE_RPC_URL=http://127.0.0.1:8766/rpc, PHONE_RPC_TOKEN. Shared Claude config via CLAUDE_CONFIG_DIR inherited. MCP config launched via absolute compiled phone-mcp path. Log stderr only, secrets scrubbed.

## Session controls and diagnostics

PermissionMode is one of default, acceptEdits, plan, auto or bypassPermissions. New and migrated sessions inherit the configured defaults. Changes emit session_updated followed by permission_mode or model_changed. The CLI reads these options at launch. ExitPlanMode approval applies mode before resolving the request. All resolved approvals emit approval_resolved.

Desktop events include activity {status}, thinking_start {key}, thinking_delta {key,text}, thinking_end {key,text?}, generated_files {paths} and upstream_error {code,category,status,attempt,address,message,elapsedMs,time}. A final thinking_end with text replaces the streamed block. Hidden blocks contain no text. A failed result or error can include failure. Successful retries leave no error card.

Authenticated GET /v1/diagnostics/requests returns {requests} with up to 50 newest-first records containing only time, path, status, elapsedMs and code. Status 0 means no HTTP response. An empty code indicates success.

Android exposes outputStatus, requestStorage, syncOutput, openOutput, statFiles {paths}, openFile and shareFile {path}. Only /workspace and /output are accepted. openUrl accepts HTTP(S).
