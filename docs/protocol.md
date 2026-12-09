# Claude Code Go protocol v1

Independent implementation. Bridge listens on 127.0.0.1:8765 by default. All /v1 routes and WebSockets require Authorization: Bearer <BRIDGE_TOKEN>. No browser Origin accepted except localhost / 127.0.0.1. JSON errors: {error:{code,message}}. All non-health operations use explicit IDs. Credentials never appear in responses or events.

## HTTP
- GET /v1/health -> {ok:true,version:string,capabilities:{desktop:boolean,cli:boolean,phone:boolean}}
- GET /v1/config -> public profile (no apiKey/authToken).
- PUT /v1/config <- {baseUrl:string,authType:"api-key"|"bearer",credential:string,model:string,claudeExecutable?:string,permissionMode?:"default"|"acceptEdits"}; process-local credential, public settings persisted. No bypass-permissions mode.
- GET /v1/sessions -> {sessions:Session[]}
- POST /v1/sessions <- {title?:string,cwd:string,mode:"desktop"|"cli"} -> Session
- GET /v1/sessions/:id -> Session
- POST /v1/sessions/:id/messages <- {text:string} -> {accepted:true}. Launch SDK; reject active lease.
- POST /v1/sessions/:id/interrupt -> {ok:true}. Wait for process/query release.
- POST /v1/sessions/:id/mode <- {mode:"desktop"|"cli"} -> Session. Stop current executor before transfer; preserve claudeSessionId. No simultaneous execution.
- POST /v1/sessions/:id/approvals <- {requestId:string,allow:boolean,updatedInput?:object} -> {ok:true}. Unknown request is error.
- GET /v1/sessions/:id/events?after=0 -> {events:Event[],latestSeq:number,truncated?:boolean}
- GET /v1/files?sessionId=UUID&path=relative -> {entries?:{name:string,path:string,isDirectory:boolean}[],content?:string,path:string}; workspace-scoped read only.

Session: {id:string,title:string,cwd:string,mode:"desktop"|"cli",status:"idle"|"running"|"error",claudeSessionId?:string,createdAt:string,updatedAt:string}.
Event: {seq:number,sessionId:string,type:string,payload:object,ts:string}. Types: user_message {text,id?} (server-persisted input; reconcile optimistic UI); text_delta {text}; assistant_message {text}; tool_start {id,name,input}; tool_result {id,content,isError?}; approval_request {requestId,toolName,input}; result {text?,costUsd?,isError?}; error {message}; status {status}; terminal_output {data}; terminal_exit {exitCode}; session_updated {session:Session}; system {message}.

## WebSockets
GET /v1/events?sessionId=UUID&after=0 sends Event JSON, including replay. Client must de-duplicate seq and ignore events for obsolete connections. Gap indicated by system event or reload via HTTP.
GET /v1/sessions/:id/terminal creates/reuses node-pty lease in CLI mode. Client messages {type:"input",data:string} or {type:"resize",cols:int,rows:int}. Server sends {type:"output",data:string} / {type:"exit",exitCode:number}. Process is not duplicated by reconnect. Output buffer replay is allowed, never input replay.

## Native Android channels
MethodChannel `dev.claudecodego/native`; EventChannel `dev.claudecodego/events`. Methods:
- capabilities -> {accessibility:boolean,screenshot:boolean,shizuku:boolean,root:boolean,androidApi:int,platform:string}
- openAccessibilitySettings / requestShizuku / requestRoot / requestScreenCapture -> status map
- startRuntime({rootfsPath?,bridgePath?,bridgeToken,port?,nodePath?,prootPath?,phoneRpcToken?,phoneRpcPort?}) -> status map. Legacy/manual host configuration; regular users use the bundled offline installer and startManagedRuntime.
- stopRuntime -> status map
- runtimeStatus -> {running:boolean,state:string,healthy:boolean,message?:string,rpcPort?:int,bootstrap:BootstrapStatus}. running means the actual Bridge child, not a Phone RPC-only service; healthy is true only after authenticated /v1/health ok.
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
