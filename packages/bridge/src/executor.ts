import { randomUUID } from 'node:crypto';
import type { Options, PermissionResult } from '@anthropic-ai/claude-agent-sdk';
import { BridgeError, object, uuid, type Session, type Mode } from './types.js';
import { ConfigManager } from './config.js';
import { SessionStore } from './store.js';
import { loadPty, officialQuery, type QueryFactory, type PtyFactory, type PtyProcess, type SdkQuery } from './adapters.js';
import { findTranscript, readTranscript, transcriptEvents, transcriptSize } from './transcript.js';

interface Deferred<T> {promise: Promise<T>; resolve: (value: T) => void}
function deferred<T>(): Deferred<T> { let resolve!: (value: T) => void; const promise = new Promise<T>(r => {resolve = r;}); return {promise, resolve}; }
interface Lease {kind: Mode; done: Deferred<void>; abort: AbortController; query?: SdkQuery; pty?: PtyProcess; stopping: boolean}
interface Approval {sessionId: string; resolve: (answer: PermissionResult) => void; input: Record<string, unknown>; dispose: () => void}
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
    try {
      const path = s.claudeSessionId ? findTranscript(this.config.env, s.cwd, s.claudeSessionId) : undefined;
      for (const event of path ? transcriptEvents(readTranscript(path, s.transcriptOffset)) : []) {
        this.store.append(id, event.type, event.payload);
        if (event.type === 'user_message') this.store.autoTitle(id, event.payload.text as string);
      }
    } catch { /* the terminal output stays the record of this run */ }
    finally { this.store.update(id, {transcriptOffset: undefined}); }
  }
  private acquire(id: string, mode: Mode): Lease {
    const session = this.store.get(id);
    if (this.leases.has(id) || this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'Session already has an executor or mode transfer', 409);
    if (session.mode !== mode) throw new BridgeError('WRONG_MODE', 'Session is not in ' + mode + ' mode', 409);
    this.config.executionEnv();
    const lease: Lease = {kind: mode, done: deferred(), abort: new AbortController(), stopping: false};
    this.leases.set(id, lease); this.store.update(id, {status: 'running'}); this.store.append(id, 'status', {status: 'running'});
    return lease;
  }
  private release(id: string, lease: Lease, failed = false): void {
    if (this.leases.get(id) !== lease) return;
    this.cancelApprovals(id); this.leases.delete(id); this.clearIdle(id);
    this.store.update(id, {status: failed ? 'error' : 'idle'}); this.store.append(id, 'status', {status: failed ? 'error' : 'idle'});
    lease.done.resolve();
  }
  private mcpServers(): NonNullable<Options['mcpServers']> {
    const phone = this.config.phoneMcp();
    return phone ? {phone} : {};
  }
  async startMessage(id: string, text: string): Promise<void> {
    await this.config.prepare();
    const lease = this.acquire(id, 'desktop');
    const s = this.store.get(id), profile = this.config.publicProfile();
    try {
      this.store.append(id, 'user_message', {text});
      this.store.autoTitle(id, text);
      const options: Options = {cwd: s.cwd, env: this.config.sdkEnv(), model: profile.model,
        permissionMode: profile.permissionMode, abortController: lease.abort, includePartialMessages: true,
        // An allocated-but-unconfirmed ID has no transcript yet: create it under that ID instead of resuming.
        ...(s.claudeSessionId ? (s.claudeSessionConfirmed === false ? {sessionId: s.claudeSessionId} : {resume: s.claudeSessionId}) : {}),
        ...(profile.claudeExecutable ? {pathToClaudeCodeExecutable: profile.claudeExecutable} : {}),
        mcpServers: this.mcpServers(), strictMcpConfig: true,
        canUseTool: (name, input, context) => this.requestApproval(id, name, input, context.signal),
        stderr: data => { this.store.append(id, 'system', {message: data.slice(0, 8192)}); },
      };
      lease.query = await this.queryFactory({prompt: text, options});
      if (lease.stopping) { lease.abort.abort(); lease.query.close(); }
      void this.consume(id, lease, s.claudeSessionId ? s.claudeSessionConfirmed !== false : undefined);
    } catch (error) {
      this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)});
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
      this.convert(id, message);
    } }
    catch (error) { if (!lease.stopping) { failed = true; this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)}); } }
    finally {
      if (failed && this.store.get(id).claudeSessionId) this.store.append(id, 'system', {message: 'Resume/execution failed; the Claude session ID is preserved. A new CLI session may have only allocated its ID before any turn was saved. Return to CLI to finish a turn, or create a new session; credentials and executable can also be corrected before retrying.'});
      lease.query?.close(); this.release(id, lease, failed);
    }
  }
  private convert(id: string, raw: unknown): void {
    const message = object(raw);
    // The SDK reports the ID of a session it created or resumed, so it is resumable.
    if (uuid.safeParse(message.session_id).success && this.store.get(id).claudeSessionId !== message.session_id) this.store.update(id, {claudeSessionId: message.session_id as string, claudeSessionConfirmed: true});
    if (message.type === 'stream_event') {
      const event = object(message.event), delta = object(event.delta);
      if (event.type === 'content_block_delta' && delta.type === 'text_delta' && typeof delta.text === 'string') this.store.append(id, 'text_delta', {text: delta.text});
    } else if (message.type === 'assistant' || message.type === 'user') {
      const content = object(message.message).content;
      if (Array.isArray(content)) {
        const blocks = content.map(object);
        const texts = blocks.filter(block => block.type === 'text' && typeof block.text === 'string').map(block => block.text as string);
        // Complete the streaming assistant bubble before tool cards can end it in UI reducers.
        if (texts.length && message.type === 'assistant') this.store.append(id, 'assistant_message', {text: texts.join('\n'), ...(typeof message.uuid === 'string' ? {messageId: message.uuid} : {})});
        for (const block of blocks) {
          if (block.type === 'tool_use') this.store.append(id, 'tool_start', {id: block.id, name: block.name, input: block.input});
          else if (block.type === 'tool_result') this.store.append(id, 'tool_result', {id: block.tool_use_id, content: block.content, isError: block.is_error === true});
        }
      }
    } else if (message.type === 'result') {
      this.store.append(id, 'result', {text: typeof message.result === 'string' ? message.result : Array.isArray(message.errors) ? message.errors.join('\n') : '',
        costUsd: typeof message.total_cost_usd === 'number' ? message.total_cost_usd : undefined, isError: message.is_error === true});
    } else if (message.type === 'system' && typeof message.subtype === 'string') this.store.append(id, 'system', {message: message.subtype});
  }
  private requestApproval(sessionId: string, toolName: string, input: Record<string, unknown>, signal: AbortSignal): Promise<PermissionResult> {
    const lease = this.leases.get(sessionId);
    if (signal.aborted || !lease || lease.stopping) return Promise.resolve({behavior: 'deny', message: 'Execution interrupted', interrupt: true});
    const requestId = randomUUID();
    return new Promise(resolve => {
      const abort = () => { const pending = this.approvals.get(requestId); if (!pending) return; this.approvals.delete(requestId); pending.dispose(); resolve({behavior: 'deny', message: 'Execution interrupted', interrupt: true}); };
      const dispose = () => signal.removeEventListener('abort', abort);
      this.approvals.set(requestId, {sessionId, resolve, input, dispose});
      signal.addEventListener('abort', abort, {once: true});
      this.store.append(sessionId, 'approval_request', {requestId, toolName, input});
    });
  }
  approve(sessionId: string, requestId: string, allow: boolean, updatedInput?: Record<string, unknown>): void {
    this.store.get(sessionId);
    const request = this.approvals.get(requestId);
    if (!request || request.sessionId !== sessionId) throw new BridgeError('APPROVAL_NOT_FOUND', 'Approval is no longer pending', 404);
    this.approvals.delete(requestId); request.dispose();
    request.resolve(allow ? {behavior: 'allow', updatedInput: updatedInput ?? request.input} : {behavior: 'deny', message: 'Declined by user'});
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
  terminal(id: string): Promise<PtyProcess> {
    const existing = this.leases.get(id);
    if (existing?.kind === 'cli' && existing.pty && !existing.stopping && !this.transitions.has(id)) return Promise.resolve(existing.pty);
    const pending = this.starting.get(id);
    if (pending) return pending;
    const start = this.startTerminal(id).finally(() => { this.starting.delete(id); });
    this.starting.set(id, start);
    return start;
  }
  private cliArgs(resume: boolean, claudeId: string): string[] {
    const profile = this.config.publicProfile(), mcp = this.config.phoneMcp();
    const args = [resume ? '--resume' : '--session-id', claudeId, '--model', profile.model, '--permission-mode', profile.permissionMode, '--strict-mcp-config'];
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
      const env = this.config.executionEnv();
      this.config.seedCliConfig(s.cwd, env);
      const claudeId = s.claudeSessionId ?? randomUUID();
      // Legacy sessions without the flag were always resumed; keep that and rely on the retry below.
      let resume = !!s.claudeSessionId && s.claudeSessionConfirmed !== false;
      // Everything the transcript gains after this point was typed in this CLI run.
      const transcriptOffset = transcriptSize(findTranscript(this.config.env, s.cwd, claudeId));
      const launch = () => spawn(profile.claudeExecutable ?? 'claude', this.cliArgs(resume, claudeId), {cwd: s.cwd, env, name: 'xterm-256color', cols: 80, rows: 24});
      const handle = new TerminalHandle(await launch());
      lease.pty = handle;
      // Allocated, not yet confirmed: the transcript only exists after the first submitted turn.
      this.store.update(id, {claudeSessionId: claudeId, claudeSessionConfirmed: resume, transcriptOffset});
      let buffer = '', flushTimer: ReturnType<typeof setTimeout> | undefined;
      const flush = () => {
        if (flushTimer) { clearTimeout(flushTimer); flushTimer = undefined; }
        while (buffer) { this.store.append(id, 'terminal_output', {data: buffer.slice(0, 64 * 1024)}); buffer = buffer.slice(64 * 1024); }
      };
      const output = (value: string) => {
        handle.emitData(value); buffer += value;
        if (buffer.length >= 32 * 1024) flush(); else flushTimer ??= setTimeout(flush, this.outputCoalesceMs);
      };
      let typed = false, retried = false;
      const write = handle.write.bind(handle);
      handle.write = data => {
        write(data);
        if (!typed && /[\r\n]/.test(data)) { typed = true; if (!resume) { resume = true; this.store.update(id, {claudeSessionConfirmed: true}); } }
      };
      const watch = (pty: PtyProcess, startedAt: number) => {
        const data = pty.onData(output);
        const exit = pty.onExit(event => {
          data.dispose(); exit.dispose();
          // A failed --resume (no transcript) or --session-id (already exists) exits at once; flip the mode and retry once.
          if (!retried && !typed && !lease.stopping && event.exitCode !== 0 && Date.now() - startedAt < this.earlyExitMs) {
            retried = true; resume = !resume;
            this.store.update(id, {claudeSessionConfirmed: resume});
            this.store.append(id, 'system', {message: resume ? 'Claude session already exists; resuming it.' : 'Saved Claude session was not found; starting it fresh with the same ID.'});
            Promise.resolve(launch()).then(next => { handle.current = next; watch(next, Date.now()); }).catch(error => {
              flush(); this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)});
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
    } catch (error) { this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)}); this.release(id, lease, true); throw error; }
  }
  async interrupt(id: string): Promise<void> {
    this.store.get(id); const lease = this.leases.get(id); if (!lease) return;
    lease.stopping = true; this.cancelApprovals(id); this.clearIdle(id);
    if (lease.query) { void lease.query.interrupt().catch(() => {}); lease.abort.abort(); lease.query.close(); }
    else if (lease.pty) lease.pty.kill('SIGTERM');
    const kill = setTimeout(() => lease.pty?.kill('SIGKILL'), Math.min(1000, this.stopTimeoutMs / 2));
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try { await Promise.race([lease.done.promise, new Promise<never>((_, reject) => {timeout = setTimeout(() => reject(new BridgeError('EXECUTOR_STOP_TIMEOUT', 'Executor has not confirmed exit; lease retained', 409)), this.stopTimeoutMs);})]); }
    finally { clearTimeout(kill); clearTimeout(timeout); }
  }
  async switchMode(id: string, mode: Mode): Promise<Session> {
    this.store.get(id);
    if (this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'A mode transfer is in progress', 409);
    this.transitions.add(id);
    try { await this.interrupt(id); return this.store.update(id, {mode, status: 'idle'}); }
    finally { this.transitions.delete(id); }
  }
  /** Stops any executor, then removes the session and its history. */
  async remove(id: string): Promise<void> {
    this.store.get(id);
    if (this.transitions.has(id)) throw new BridgeError('EXECUTOR_BUSY', 'A mode transfer is in progress', 409);
    this.transitions.add(id);
    try { await this.starting.get(id)?.catch(() => {}); await this.interrupt(id); this.clearIdle(id); this.attachments.delete(id); this.detachedAt.delete(id); this.store.delete(id); }
    finally { this.transitions.delete(id); }
  }
  async close(): Promise<void> {
    for (const id of [...this.idleTimers.keys()]) this.clearIdle(id);
    await Promise.all([...this.leases.keys()].map(id => this.interrupt(id)));
  }
}
