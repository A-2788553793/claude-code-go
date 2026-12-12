import { Deliverables } from './deliverables.js';
import { diagnose, type UpstreamFailure } from './diagnostics.js';
import { randomUUID } from 'node:crypto';
import type { Options, PermissionResult } from '@anthropic-ai/claude-agent-sdk';
import { BridgeError, object, uuid, type Session, type Mode } from './types.js';
import { ConfigManager } from './config.js';
import { SessionStore } from './store.js';
import { loadPty, officialQuery, type QueryFactory, type PtyFactory, type PtyProcess, type SdkQuery } from './adapters.js';
import { findTranscript, cliSegments, transcriptSize } from './transcript.js';

interface Deferred<T> {promise: Promise<T>; resolve: (value: T) => void}
function deferred<T>(): Deferred<T> { let resolve!: (value: T) => void; const promise = new Promise<T>(r => {resolve = r;}); return {promise, resolve}; }
interface Command {name:string; description:string; argumentHint:string; terminal:boolean}
const builtins = ['help','model','rename','clear'];
interface Lease {
  plainSlash?:boolean;
  terminalCommands?: Set<string>;
  command?:string;
  stderr?: string; failure?: UpstreamFailure; files?: Deliverables;
  corrected?: Map<string,string>; hidden?: Set<number>; thoughts?: Map<number,string>; completed?: string[]; ready?: boolean; terminalStart?: number; flush?: () => void;
  kind: Mode; done: Deferred<void>; abort: AbortController; query?: SdkQuery; pty?: PtyProcess; stopping: boolean}
interface Approval {toolName: string; sessionId: string; resolve: (answer: PermissionResult) => void; input: Record<string, unknown>; dispose: () => void}
export interface ExecutorOptions {
  stopTimeoutMs?: number;
  /** A CLI with no attached terminal is stopped after this long; its Claude session resumes on the next attach. */
  cliIdleMs?: number;
  /** Maximum concurrently running CLI processes; idle ones are stopped first to make room. */
  maxCli?: number;
  /** A CLI that exits non-zero this soon without user input is treated as a failed resume and retried once. */
  earlyExitMs?: number;
  /** Terminal output is merged for this long before it becomes one event. */
  outputCoalesceMs?: number;
}

/** Stable handle for the terminal socket even if the underlying CLI process is replaced by a retry. */
class TerminalHandle implements PtyProcess {
  private dataHandlers = new Set<(data: string) => void>();
  private exitHandlers = new Set<(event: {exitCode: number; signal?: number}) => void>();
  constructor(public current: PtyProcess) {}
  write(data: string): void { this.current.write(data); }
  resize(cols: number, rows: number): void { this.current.resize(cols, rows); }
  kill(signal?: string): void { this.current.kill(signal); }
  onData(handler: (data: string) => void) { this.dataHandlers.add(handler); return {dispose: () => { this.dataHandlers.delete(handler); }}; }
  onExit(handler: (event: {exitCode: number; signal?: number}) => void) { this.exitHandlers.add(handler); return {dispose: () => { this.exitHandlers.delete(handler); }}; }
  emitData(data: string): void { for (const handler of this.dataHandlers) handler(data); }
  emitExit(event: {exitCode: number; signal?: number}): void { for (const handler of this.exitHandlers) handler(event); }
}

export class Executor {
  private leases = new Map<string, Lease>();
  private transitions = new Set<string>();
  private approvals = new Map<string, Approval>();
  /** In-flight CLI starts, so a second terminal socket waits instead of failing with EXECUTOR_BUSY. */
  private starting = new Map<string, Promise<PtyProcess>>();
  private attachments = new Map<string, number>();
  private idleTimers = new Map<string, ReturnType<typeof setTimeout>>();
  private detachedAt = new Map<string, number>();
  readonly stopTimeoutMs: number;
  private readonly cliIdleMs: number;
  private readonly maxCli: number;
  private readonly earlyExitMs: number;
  private readonly outputCoalesceMs: number;
  constructor(readonly store: SessionStore, readonly config: ConfigManager,
    private queryFactory: QueryFactory = officialQuery, private ptyFactory?: PtyFactory, options: ExecutorOptions | number = {}) {
    store.defaults = () => {
      const {model,permissionMode} = config.publicProfile();
      return {model,permissionMode};
    };
    for (const s of store.list()) if (!s.model || !s.permissionMode) store.update(s.id, {
      model:s.model ?? config.publicProfile().model, permissionMode:s.permissionMode ?? config.publicProfile().permissionMode});
    config.diagnostics.onFailure = (id,failure) => {
      const lease = this.leases.get(id);
      if (!lease || lease.stopping) return;
      lease.failure = failure;
      this.store.append(id,'upstream_error',{...failure});
    };
    const o = typeof options === 'number' ? {stopTimeoutMs: options} : options;
    this.stopTimeoutMs = o.stopTimeoutMs ?? 5000;
    this.cliIdleMs = o.cliIdleMs ?? 10 * 60 * 1000;
    this.maxCli = o.maxCli ?? 3;
    this.earlyExitMs = o.earlyExitMs ?? 8000;
    this.outputCoalesceMs = o.outputCoalesceMs ?? 16;
    // A bridge that died while a CLI ran still owes the timeline that CLI's turns.
    for (const s of store.list()) if (s.transcriptOffset !== undefined) this.importCliTranscript(s.id);
  }
  /**
   * CLI turns are written only to Claude's own transcript, so after a CLI exits its new
   * entries are converted to the events desktop turns produce. Never blocks the exit.
   */
  private importCliTranscript(id: string): void {
    const s = this.store.get(id);
    if (s.transcriptOffset === undefined) return;
    if (!s.claudeSessionId) return;
    try {
      const ended = s.transcriptEnded ?? Date.now();
      if (s.transcriptEnded === undefined) this.store.update(id,{transcriptEnded:ended});
      const {parts,pending,fresh} = cliSegments(this.config.env,s.cwd,s.claudeSessionId,s.transcriptOffset,s.transcriptStarted,ended);
      const seen = new Set(this.store.replay(id).events.map(e => e.payload.importKey));
      for (const part of parts) {
        const append = (type:string, payload:Record<string,unknown>, key:string) => {
          const importKey = part.id + ':' + type + ':' + key;
          if (seen.has(importKey)) return;
          seen.add(importKey);
          this.store.append(id,type,{...payload,importKey});
          if (type === 'user_message') this.store.autoTitle(id,payload.text as string);
        };
        if (part.boundary) append('context_cleared',{source:'cli',boundary:part.boundary},part.boundary);
        part.events.forEach((e,i) => append(e.type,e.payload,String(e.payload.messageId ?? e.payload.id ?? i)));
      }
      if (pending) return;
      const last = parts.at(-1)!;
      this.store.update(id,{transcriptOffset:undefined,transcriptStarted:undefined,transcriptEnded:undefined,
        ...(fresh ? {claudeSessionId:undefined,claudeSessionConfirmed:undefined} :
          last.boundary ? {claudeSessionId:last.id,claudeSessionConfirmed:true} : {})});
      this.store.flush();
    } catch { /* Retry from the durable launch checkpoint before the next turn. */ }
  }
  private finishImport(id:string) {
    this.importCliTranscript(id);
    if (this.store.get(id).transcriptOffset !== undefined)
      throw new BridgeError('IMPORT_PENDING','CLI transcript is incomplete or ambiguous. Retry after it finishes writing.',409);
  }
  private acquire(id: string, mode: Mode): Lease {
    const session = this.store.get(id);
    if (this.leases.has(id) || this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'Session already has an executor or mode transfer', 409);
    if (session.mode !== mode) throw new BridgeError('WRONG_MODE', 'Session is not in ' + mode + ' mode', 409);
    this.finishImport(id);
    this.config.executionEnv();
    const lease: Lease = {kind: mode, done: deferred(), abort: new AbortController(), stopping: false};
    this.leases.set(id, lease); this.store.update(id, {status: 'running'}); this.store.append(id, 'status', {status: 'running'});
    return lease;
  }
  private release(id: string, lease: Lease, failed = false): void {
    if (this.leases.get(id) !== lease) return;
    this.config.revoke(id); this.cancelApprovals(id); this.leases.delete(id); this.clearIdle(id);
    this.store.update(id, {status: failed ? 'error' : 'idle'}); this.store.append(id, 'status', {status: failed ? 'error' : 'idle'});
    lease.done.resolve();
  }
  private mcpServers(): NonNullable<Options['mcpServers']> {
    const phone = this.config.phoneMcp();
    return phone ? {phone} : {};
  }
  private catalogs = new Map<string,Command[]>();
  commands(id:string) {
    this.store.get(id);
    return [...builtins.map(name => ({name,description:'',argumentHint:'',terminal:false})), ...this.catalogs.get(id) ?? []];
  }
  private async updateCommands(id:string, lease:Lease, data:Record<string,unknown>) {
    if (lease.plainSlash) return;
    const changed = data.subtype === 'commands_changed';
    const details = changed && Array.isArray(data.commands) ? data.commands.map(object) :
      (await lease.query?.supportedCommands?.().catch(() => []) ?? []).map(object);
    if (!changed) lease.terminalCommands = new Set(Array.isArray(data.terminal_slash_commands) ? data.terminal_slash_commands : []);
    const terminal = lease.terminalCommands ?? new Set<string>();
    const names = changed ? details.map(d => d.name) : Array.isArray(data.slash_commands) ? data.slash_commands : [];
    const list:Command[] = [];
    for (const name of new Set([...names,...terminal])) {
      if (typeof name !== 'string' || !/^[\p{L}\p{N}_:-]+$/u.test(name) || builtins.includes(name)) continue;
      const info = details.find(d => d.name === name);
      // Only verified headless built-ins and loaded skills can be sent to the SDK.
      if (!terminal.has(name) && name !== 'compact' && (!info || info.builtin)) continue;
      list.push({name,terminal:terminal.has(name),description:this.config.redactor.text(String(info?.description ?? '')),
        argumentHint:this.config.redactor.text(String(info?.argumentHint ?? ''))});
    }
    this.catalogs.set(id,list);
  }
  async command(id:string, text:string, confirmed:boolean) {
    const s = this.store.get(id);
    if (s.mode !== 'desktop') throw new BridgeError('WRONG_MODE','Switch to graphical mode',409);
    if (this.leases.has(id) || this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY','Session is busy',409);
    const match = /^\/([\p{L}\p{N}_:-]+)(?:\s+([\s\S]*))?$/u.exec(text);
    const name = match?.[1] ?? '', args = match?.[2]?.trim() ?? '';
    const command = this.commands(id).find(c => c.name === name);
    if (!command) throw new BridgeError('UNKNOWN_COMMAND','Command not found');
    if (command.terminal) throw new BridgeError('CLI_ONLY','Switch to CLI to use this command');
    if ((name === 'clear' && !confirmed) || (['clear','help'].includes(name) && args) ||
        (['model','rename'].includes(name) && (!args || args.length > 200 || /[\r\n]/.test(args))))
      throw new BridgeError('INVALID_COMMAND','Check command arguments and confirmation');
    if (name === 'help') return {commands:this.commands(id)};
    if (name === 'rename') return {session:this.store.rename(id,args)};
    if (name === 'model') return {session:await this.change(id,{model:args})};
    if (name === 'clear') {
      this.importCliTranscript(id);
      const session = this.store.update(id,{claudeSessionId:undefined,claudeSessionConfirmed:undefined,
        transcriptOffset:undefined,transcriptStarted:undefined,transcriptEnded:undefined});
      this.catalogs.delete(id);
      this.store.append(id,'context_cleared',{boundary:randomUUID(),source:'desktop'});
      this.store.flush();
      return {session};
    }
    await this.startMessage(id,text,name);
    return {accepted:true};
  }
  async startMessage(id: string, text: string, command?:string): Promise<void> {
    await this.config.prepare();
    const lease = this.acquire(id, 'desktop');
    let s = this.store.get(id);
    const profile = this.config.publicProfile();
    try {
      lease.command = command;
      lease.plainSlash = !command && text.trimStart().startsWith('/');
      this.store.append(id, command ? 'command_started' : 'user_message', {text});
      if (!command) this.store.autoTitle(id, text);
      lease.files = new Deliverables(s.cwd);
      await lease.files.start();
      s = this.store.get(id);
      const options: Options = {...(lease.plainSlash ? {extraArgs:{'disable-slash-commands':null}} : {}), cwd: s.cwd, env: this.config.sdkEnv(s), model: s.model,
        permissionMode: this.sdkMode(s.permissionMode), // PRoot reports uid 0. Even the SDK's opt-in flag alone makes the CLI refuse to start there.
        allowDangerouslySkipPermissions: process.getuid?.() !== 0 && (s.permissionMode === 'bypassPermissions' || !profile.confirmPhone),
        ...(this.config.env.CLAUDE_CONFIG_DIR ? {settingSources: ['user' as const]} : {}), abortController: lease.abort, includePartialMessages: true,
        // An allocated-but-unconfirmed ID has no transcript yet: create it under that ID instead of resuming.
        ...(s.claudeSessionId ? (s.claudeSessionConfirmed === false ? {sessionId: s.claudeSessionId} : {resume: s.claudeSessionId}) : {}),
        ...(profile.claudeExecutable ? {pathToClaudeCodeExecutable: profile.claudeExecutable} : {}),
        mcpServers: this.mcpServers(), strictMcpConfig: true,
        canUseTool: (name, input, context) => this.requestApproval(id, name, input, context.signal),
        stderr: data => { const safe = this.config.redactor.text(data);
          console.error(safe);
          lease.stderr = ((lease.stderr ?? '') + safe).trimEnd().split('\n').slice(-5).join('\n').slice(-2048) + '\n'; },
      };
      lease.query = await this.queryFactory({prompt: text, options});
      if (lease.stopping) { lease.abort.abort(); lease.query.close(); }
      void this.consume(id, lease, s.claudeSessionId ? s.claudeSessionConfirmed !== false : undefined);
    } catch (error) {
      this.store.append(id, 'error', {message: String(error), failure: this.failure(lease,String(error))});
      this.release(id, lease, true); throw error;
    }
  }
  /** `resumed` is true for --resume, false for a pre-allocated --session-id, undefined for a brand-new session. */
  private async consume(id: string, lease: Lease, resumed?: boolean): Promise<void> {
    let failed = false;
    try { for await (const message of lease.query!) {
      const data = object(message);
      if (data.type === 'result' && data.is_error === true) {
        failed = true;
        // Self-heal the resume mode so the next turn uses the variant that matches the saved transcript.
        const errors = Array.isArray(data.errors) ? data.errors.join('\n') : String(data.result ?? '');
        if (resumed === true && /no conversation found|session.*not found/i.test(errors)) this.store.update(id, {claudeSessionConfirmed: false});
        if (resumed === false && /already (?:in use|exists)/i.test(errors)) this.store.update(id, {claudeSessionConfirmed: true});
      }
      if (data.type === 'system' && (data.subtype === 'init' || data.subtype === 'commands_changed'))
        await this.updateCommands(id,lease,data);
      this.convert(id, message, lease);
    } }
    catch (error) { if (!lease.stopping) { failed = true; this.store.append(id, 'error', {message: String(error), failure: this.failure(lease,String(error))}); } }
    finally {
      if (failed && !lease.failure && this.store.get(id).claudeSessionId) this.store.append(id, 'system', {message: 'Resume/execution failed; the Claude session ID is preserved. A new CLI session may have only allocated its ID before any turn was saved. Return to CLI to finish a turn, or create a new session; credentials and executable can also be corrected before retrying.'});
      const paths = await lease.files?.finish().catch(() => []);
      if (paths?.length) this.store.append(id,'generated_files',{paths});
      lease.query?.close(); this.release(id, lease, failed);
    }
  }
  private failure(lease: Lease, text: string) {
    const detail = this.config.redactor.text(text + (lease.stderr && !text.includes(lease.stderr.trim()) ? '\n' + lease.stderr : ''));
    return lease.failure ? {...lease.failure, message: [lease.failure.message,lease.stderr].filter(Boolean).join('\n')} :
      diagnose(detail,0,this.config.publicProfile().baseUrl);
  }
  private convert(id: string, raw: unknown, lease: Lease): void {
    const message = object(raw);
    if (message.type === 'system' && message.subtype === 'init' && message.permissionMode === 'default' &&
        this.store.get(id).permissionMode === 'auto') {
      this.store.update(id,{permissionMode:'default'});
      this.store.append(id,'permission_mode',{permissionMode:'default',unavailable:'auto'});
    }
    // The SDK reports the ID of a session it created or resumed, so it is resumable.
    if (uuid.safeParse(message.session_id).success && (this.store.get(id).claudeSessionId !== message.session_id || this.store.get(id).claudeSessionConfirmed === false)) this.store.update(id, {claudeSessionId: message.session_id as string, claudeSessionConfirmed: true});
    if (message.type === 'system' && message.subtype === 'local_command_output' && typeof message.content === 'string') {
      this.store.append(id,'command_output',{text:message.content});
    } else if (message.type === 'system' && message.subtype === 'compact_boundary' && lease.command === 'compact') {
      this.store.append(id,'context_compacted',{});
    } else if (message.type === 'stream_event') {
      const event = object(message.event), delta = object(event.delta);
      const block = object(event.content_block), index = Number(event.index ?? 0);
      const thoughts = lease.thoughts ??= new Map();
      if (event.type === 'content_block_start' && ['thinking','redacted_thinking'].includes(String(block.type))) {
        const key = randomUUID();
        thoughts.set(index,key);
        if (block.type === 'redacted_thinking') (lease.hidden ??= new Set()).add(index);
        this.store.append(id,'thinking_start',{key});
      }
      if (!lease.hidden?.has(index) && delta.type === 'thinking_delta' && typeof delta.thinking === 'string') {
        this.store.append(id,'thinking_delta',{key:thoughts.get(index),text:delta.thinking});
      }
      if (event.type === 'content_block_stop' && thoughts.has(index)) {
        const key = thoughts.get(index)!;
        thoughts.delete(index); lease.hidden?.delete(index);
        const text = lease.corrected?.get(key);
        if (text === undefined) (lease.completed ??= []).push(key);
        lease.corrected?.delete(key);
        this.store.append(id,'thinking_end',text ? {key,text} : {key});
      }
      if (event.type === 'content_block_delta' && delta.type === 'text_delta' && typeof delta.text === 'string') this.store.append(id, 'text_delta', {text: delta.text});
    } else if (message.type === 'assistant' || message.type === 'user') {
      const content = object(message.message).content;
      if (Array.isArray(content)) {
        const blocks = content.map(object);
        const texts = blocks.filter(block => block.type === 'text' && typeof block.text === 'string').map(block => block.text as string);
        if (message.type === 'assistant' && message.error) {
          lease.failure ??= this.failure(lease,texts.join(' '));
          return;
        }
        if (message.type === 'assistant') lease.failure = undefined;
        for (const block of blocks) if (block.type === 'thinking' || block.type === 'redacted_thinking') {
          const key = lease.completed?.shift();
          const text = block.type === 'thinking' ? block.thinking : undefined;
          if (key) {
            if (text) this.store.append(id,'thinking_end',{key,text});
          } else {
            // SDK 0.3.337 can emit the assembled block immediately before its streaming stop.
            const active = [...(lease.thoughts?.values() ?? [])].find(k => !lease.corrected?.has(k));
            if (active) {
              (lease.corrected ??= new Map()).set(active,typeof text === 'string' ? text : '');
            } else {
              const key = randomUUID();
              this.store.append(id,'thinking_start',{key});
              this.store.append(id,'thinking_end',text ? {key,text} : {key});
            }
          }
        }
        // Complete the streaming assistant bubble before tool cards can end it in UI reducers.
        if (texts.length && message.type === 'assistant') this.store.append(id, 'assistant_message', {text: texts.join('\n'), ...(typeof message.uuid === 'string' ? {messageId: message.uuid} : {})});
        for (const block of blocks) {
          if (block.type === 'tool_use') lease.files?.tool(block.name,object(block.input));
          if (block.type === 'tool_use') this.store.append(id, 'tool_start', {id: block.id, name: block.name, input: block.input});
          else if (block.type === 'tool_result') this.store.append(id, 'tool_result', {id: block.tool_use_id, content: block.content, isError: block.is_error === true});
        }
      }
    } else if (message.type === 'result') {
      this.store.append(id, 'result', {failure: message.is_error ? this.failure(lease,String(message.result ?? message.errors ?? '')) : undefined, text: typeof message.result === 'string' ? message.result : Array.isArray(message.errors) ? message.errors.join('\n') : '',
        costUsd: typeof message.total_cost_usd === 'number' ? message.total_cost_usd : undefined, isError: message.is_error === true});
    } else if (message.type === 'system' && message.subtype === 'api_retry') {
      const attempt = Number(message.attempt ?? 1);
      if (!lease.failure || lease.failure.attempt < attempt) {
        const failure = diagnose(String(message.error),Number(message.error_status ?? 0),this.config.publicProfile().baseUrl,0,attempt);
        lease.failure = failure;
        this.store.append(id,'upstream_error',{...failure});
      }
    } else if (message.type === 'system' && message.subtype === 'status') {
      if (message.status === 'compacting' || message.status === null)
        this.store.append(id,'activity',{status:message.status ?? 'thinking'});
      else console.debug('SDK status',this.config.redactor.text(String(message.status)));
    }
  }
  private sdkMode(mode: Session['permissionMode']) {
    return mode === 'bypassPermissions' && (this.config.publicProfile().confirmPhone || process.getuid?.() === 0) ? 'default' : mode;
  }
  private permits(mode: Session['permissionMode'], name: string) {
    if (name === 'ExitPlanMode') return false;
    if (mode === 'acceptEdits') return ['Write','Edit','MultiEdit','NotebookEdit'].includes(name);
    return mode === 'bypassPermissions' && !(name.startsWith('mcp__phone__') && this.config.publicProfile().confirmPhone);
  }
  async change(id: string, patch: Pick<Session,'permissionMode'|'model'>, planId?: string) {
    const s = this.store.get(id), query = this.leases.get(id)?.query;
    const {permissionMode,model} = patch;
    if (permissionMode && permissionMode !== s.permissionMode) {
      if (query) {
        if (!query.setPermissionMode) throw new BridgeError('MODE_UNAVAILABLE','Mode unavailable');
        const requested = this.sdkMode(permissionMode)!;
        try {
          const actual = object(await query.setPermissionMode(requested)).mode;
          if (actual && actual !== requested) throw new Error();
        } catch {
          if (permissionMode === 'auto') this.store.append(id,'permission_mode',{permissionMode:s.permissionMode,unavailable:'auto'});
          throw new BridgeError('MODE_UNAVAILABLE','Mode unavailable',409);
        }
      }
      this.store.update(id,{permissionMode});
      this.store.append(id,'permission_mode',{permissionMode});
      for (const [key,a] of this.approvals) if (a.sessionId === id && key !== planId && this.permits(permissionMode,a.toolName))
        this.approve(id,key,true);
    }
    if (model && model !== s.model) {
      if (query) {
        if (!query.setModel) throw new BridgeError('MODEL_UNAVAILABLE','Model unavailable');
        try { await query.setModel(model); } catch { throw new BridgeError('MODEL_UNAVAILABLE','Model unavailable',409); }
      }
      this.store.update(id,{model,previousModel:s.model});
      this.store.append(id,'model_changed',{model});
    }
    return this.store.get(id);
  }
  async answer(id: string, requestId: string, allow: boolean, input?: Record<string,unknown>, mode?: 'default'|'acceptEdits', feedback?: string) {
    const request = this.approvals.get(requestId);
    if (request?.sessionId === id && request.toolName === 'ExitPlanMode' && allow)
      await this.change(id,{permissionMode:mode ?? 'default'},requestId);
    this.approve(id,requestId,allow,input,feedback);
  }
  private requestApproval(sessionId: string, toolName: string, input: Record<string, unknown>, signal: AbortSignal): Promise<PermissionResult> {
    const lease = this.leases.get(sessionId);
    if (signal.aborted || !lease || lease.stopping) return Promise.resolve({behavior: 'deny', message: 'Execution interrupted', interrupt: true});
    // In acceptEdits, the SDK can still ask about sensitive or out-of-scope edits.
    const mode = this.store.get(sessionId).permissionMode;
    if (mode === 'bypassPermissions' && this.permits(mode,toolName)) return Promise.resolve({behavior:'allow',updatedInput:input});
    const requestId = randomUUID();
    return new Promise(resolve => {
      const abort = () => { const pending = this.approvals.get(requestId); if (!pending) return; this.approvals.delete(requestId); pending.dispose(); resolve({behavior: 'deny', message: 'Execution interrupted', interrupt: true}); };
      const dispose = () => signal.removeEventListener('abort', abort);
      this.approvals.set(requestId, {sessionId, toolName, resolve, input, dispose});
      signal.addEventListener('abort', abort, {once: true});
      this.store.append(sessionId, 'approval_request', {requestId, toolName, input});
    });
  }
  approve(sessionId: string, requestId: string, allow: boolean, updatedInput?: Record<string, unknown>, feedback?: string): void {
    this.store.get(sessionId);
    const request = this.approvals.get(requestId);
    if (!request || request.sessionId !== sessionId) throw new BridgeError('APPROVAL_NOT_FOUND', 'Approval is no longer pending', 404);
    this.approvals.delete(requestId); request.dispose();
    this.store.append(sessionId,'approval_resolved',{requestId,allow});
    request.resolve(allow ? {behavior: 'allow', updatedInput: updatedInput ?? request.input} : {behavior: 'deny', message: feedback || 'Declined by user'});
  }
  private cancelApprovals(id: string): void {
    for (const [key, request] of this.approvals) if (request.sessionId === id) {
      this.approvals.delete(key); request.dispose(); request.resolve({behavior: 'deny', message: 'Execution interrupted', interrupt: true});
    }
  }
  /** Terminal sockets register here so CLIs nobody is watching are stopped after cliIdleMs. */
  attach(id: string): () => void {
    this.attachments.set(id, (this.attachments.get(id) ?? 0) + 1); this.clearIdle(id); this.detachedAt.delete(id);
    let released = false;
    return () => {
      if (released) return; released = true;
      const count = (this.attachments.get(id) ?? 1) - 1;
      if (count > 0) { this.attachments.set(id, count); return; }
      this.attachments.delete(id); this.detachedAt.set(id, Date.now());
      if (this.leases.get(id)?.kind !== 'cli') return;
      const timer = setTimeout(() => {
        this.idleTimers.delete(id);
        if (this.attachments.has(id) || this.leases.get(id)?.kind !== 'cli') return;
        this.store.append(id, 'system', {message: 'CLI stopped after being idle without a terminal; reopening the terminal resumes the same Claude session.', idleStop: true});
        void this.interrupt(id).catch(() => {});
      }, this.cliIdleMs);
      timer.unref?.(); this.idleTimers.set(id, timer);
    };
  }
  private clearIdle(id: string): void { const timer = this.idleTimers.get(id); if (timer) { clearTimeout(timer); this.idleTimers.delete(id); } }
  /** Stops the longest-detached CLI when starting another would exceed maxCli. */
  private async makeRoomForCli(id: string): Promise<void> {
    const running = [...this.leases].filter(([key, lease]) => key !== id && lease.kind === 'cli' && !lease.stopping).map(([key]) => key);
    const starting = [...this.starting.keys()].filter(key => key !== id).length;
    if (running.length + starting < this.maxCli) return;
    const idle = running.filter(key => !this.attachments.has(key)).sort((a, b) => (this.detachedAt.get(a) ?? 0) - (this.detachedAt.get(b) ?? 0));
    if (!idle.length) throw new BridgeError('CLI_LIMIT', 'Too many terminals are open; close one before starting another CLI', 409);
    this.store.append(idle[0]!, 'system', {message: 'CLI stopped to free resources for another terminal; reopening resumes the same Claude session.', idleStop: true});
    await this.interrupt(idle[0]!);
  }
  terminalState(id: string) {
    const lease = this.leases.get(id);
    lease?.flush?.();
    return {start:lease?.terminalStart,ready:lease?.ready};
  }
  terminal(id: string): Promise<PtyProcess> {
    const existing = this.leases.get(id);
    if (existing?.kind === 'cli' && existing.pty && !existing.stopping && !this.transitions.has(id)) return Promise.resolve(existing.pty);
    const pending = this.starting.get(id);
    if (pending) return pending;
    const start = this.startTerminal(id).finally(() => { this.starting.delete(id); });
    this.starting.set(id, start);
    return start;
  }
  private cliArgs(resume: boolean, claudeId: string, session: Session): string[] {
    const profile = this.config.publicProfile(), mcp = this.config.phoneMcp();
    const args = [resume ? '--resume' : '--session-id', claudeId, '--model', session.model ?? profile.model, '--permission-mode', this.sdkMode(session.permissionMode) ?? profile.permissionMode, '--strict-mcp-config'];
    // The interactive CLI has no host canUseTool callback. Grant only built-ins when phone confirmation is required.
    if (session.permissionMode === 'bypassPermissions' && this.sdkMode(session.permissionMode) === 'default') {
      args.push('--allowedTools', 'Bash,Read,Write,Edit,MultiEdit,NotebookEdit,Glob,Grep,WebFetch,WebSearch,Agent' +
        (profile.confirmPhone ? '' : ',mcp__phone'));
    }
    // Tokens travel in the child environment, never in argv/process listings.
    if (mcp) args.push('--mcp-config', JSON.stringify({mcpServers: {phone: {...mcp, env: Object.fromEntries(Object.keys(mcp.env).map(key => [key, '$' + '{' + key + '}']))}}}));
    return args;
  }
  private async startTerminal(id: string): Promise<PtyProcess> {
    await this.config.prepare();
    if (this.store.get(id).mode === 'cli') await this.makeRoomForCli(id);
    const lease = this.acquire(id, 'cli');
    try {
      const spawn = this.ptyFactory ?? await loadPty();
      const s = this.store.get(id), profile = this.config.publicProfile();
      const env = this.config.executionEnv(s);
      this.config.seedCliConfig(s.cwd, env);
      const claudeId = s.claudeSessionId ?? randomUUID();
      // Legacy sessions without the flag were always resumed; keep that and rely on the retry below.
      let resume = !!s.claudeSessionId && s.claudeSessionConfirmed !== false;
      // Everything the transcript gains after this point was typed in this CLI run.
      const transcriptStarted = Date.now();
      const transcriptOffset = transcriptSize(findTranscript(this.config.env, s.cwd, claudeId));
      const launch = () => spawn(profile.claudeExecutable ?? 'claude', this.cliArgs(resume, claudeId,s), {cwd: s.cwd, env, name: 'xterm-256color', cols: 80, rows: 24});
      const handle = new TerminalHandle(await launch());
      lease.pty = handle;
      // Allocated, not yet confirmed: the transcript only exists after the first submitted turn.
      this.store.update(id, {claudeSessionId: claudeId, claudeSessionConfirmed: resume, transcriptOffset, transcriptStarted});
      this.store.flush();
      let buffer = '', flushTimer: ReturnType<typeof setTimeout> | undefined;
      const flush = () => {
        if (flushTimer) { clearTimeout(flushTimer); flushTimer = undefined; }
        while (buffer) { this.store.append(id, 'terminal_output', {data: buffer.slice(0, 64 * 1024)}); buffer = buffer.slice(64 * 1024); }
      };
      lease.flush = flush;
      let readyTimer: ReturnType<typeof setTimeout>, prefix = '', started = 0;
      const ready = () => {
        if (lease.ready || lease.stopping) return;
        lease.ready = true;
        clearTimeout(readyTimer);
        handle.emitData('');
      };
      const output = (value: string) => {
        if (lease.stopping) return;
        if (Date.now()-started < 5000 || prefix) {
          value = prefix + value;
          prefix = value.match(/\x1b(?:\[(?:0|\??(?:1(?:0(?:4(?:9)?)?)?)?)?)?$/)?.[0] ?? '';
          value = value.slice(0,value.length-prefix.length).replace(/\x1b\[0?c/g,() => {
            handle.current.write('\x1b[?1;2c'); return '';
          });
        }
        if (!value) return;
        if (!lease.ready) {
          const index = value.indexOf('\x1b[?1049h');
          if (index < 0) { handle.emitData(value); return; }
          value = value.slice(index);
          ready();
        }
        handle.emitData(value); buffer += value;
        if (buffer.length >= 32 * 1024) flush(); else flushTimer ??= setTimeout(flush, this.outputCoalesceMs);
      };
      let typed = false, retried = false;
      const write = handle.write.bind(handle);
      handle.write = data => {
        if (Date.now()-started < 5000) data = data.replace(/\x1b\[\?[\d;]*c/g,'');
        if (!data) return;
        write(data);
        if (!typed && /[\r\n]/.test(data)) { typed = true; if (!resume) { resume = true; this.store.update(id, {claudeSessionConfirmed: true}); } }
      };
      const watch = (pty: PtyProcess, startedAt: number) => {
        started = startedAt; prefix = ''; lease.ready = false;
        lease.terminalStart = this.store.append(id,'terminal_start',{}).seq;
        readyTimer = setTimeout(ready,5000);
        const data = pty.onData(output);
        const exit = pty.onExit(event => {
          clearTimeout(readyTimer); data.dispose(); exit.dispose(); flush();
          // A failed --resume (no transcript) or --session-id (already exists) exits at once; flip the mode and retry once.
          if (!retried && !typed && !lease.stopping && event.exitCode !== 0 && Date.now() - startedAt < this.earlyExitMs) {
            retried = true; resume = !resume;
            this.store.update(id, {claudeSessionConfirmed: resume});
            this.store.append(id, 'system', {message: resume ? 'Claude session already exists; resuming it.' : 'Saved Claude session was not found; starting it fresh with the same ID.'});
            Promise.resolve(launch()).then(next => { handle.current = next; watch(next, Date.now()); }).catch(error => {
              flush(); this.store.append(id, 'error', {message: String(error), failure: this.failure(lease,String(error))});
              this.importCliTranscript(id);
              this.store.append(id, 'terminal_exit', {exitCode: event.exitCode}); handle.emitExit(event); this.release(id, lease, true);
            });
            return;
          }
          flush(); this.importCliTranscript(id); this.store.append(id, 'terminal_exit', {exitCode: event.exitCode}); handle.emitExit(event);
          this.release(id, lease, event.exitCode !== 0 && !lease.stopping);
        });
      };
      watch(handle.current, Date.now());
      if (lease.stopping) handle.kill('SIGTERM');
      if (!this.attachments.has(id)) this.attach(id)();
      return handle;
    } catch (error) { this.store.append(id, 'error', {message: String(error), failure: this.failure(lease,String(error))}); this.release(id, lease, true); throw error; }
  }
  async interrupt(id: string, graceful = false): Promise<void> {
    this.store.get(id); const lease = this.leases.get(id); if (!lease) return;
    lease.stopping = true; this.cancelApprovals(id); this.clearIdle(id);
    if (lease.query) { void lease.query.interrupt().catch(() => {}); lease.abort.abort(); lease.query.close(); }
    else if (lease.pty) {
      if (graceful) {
        for (const delay of [350,1650]) {
          lease.pty.write('\x03');
          let timer: ReturnType<typeof setTimeout> | undefined;
          await Promise.race([lease.done.promise,new Promise<void>(r => {timer=setTimeout(r,delay);})]);
          clearTimeout(timer);
          if (!this.leases.has(id)) return;
        }
      }
      lease.pty.kill('SIGTERM');
    }
    const kill = setTimeout(() => lease.pty?.kill('SIGKILL'), Math.min(1000, this.stopTimeoutMs / 2));
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try { await Promise.race([lease.done.promise, new Promise<never>((_, reject) => {timeout = setTimeout(() => reject(new BridgeError('EXECUTOR_STOP_TIMEOUT', 'Executor has not confirmed exit; lease retained', 409)), this.stopTimeoutMs);})]); }
    finally { clearTimeout(kill); clearTimeout(timeout); }
  }
  async switchMode(id: string, mode: Mode): Promise<Session> {
    this.store.get(id);
    if (this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'A mode transfer is in progress', 409);
    this.transitions.add(id);
    try { await this.interrupt(id,mode === 'desktop'); return this.store.update(id, {mode, status: 'idle'}); }
    finally { this.transitions.delete(id); }
  }
  /** Stops any executor, then removes the session and its history. */
  async remove(id: string): Promise<void> {
    this.store.get(id);
    if (this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'A mode transfer is in progress', 409);
    this.transitions.add(id);
    try { await this.starting.get(id)?.catch(() => {}); await this.interrupt(id); this.clearIdle(id); this.attachments.delete(id); this.detachedAt.delete(id); this.catalogs.delete(id); this.store.delete(id); }
    finally { this.transitions.delete(id); }
  }
  async close(): Promise<void> {
    for (const id of [...this.idleTimers.keys()]) this.clearIdle(id);
    await Promise.all([...this.leases.keys()].map(id => this.interrupt(id)));
  }
}
