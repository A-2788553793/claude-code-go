import { randomUUID } from 'node:crypto';
import type { Options, PermissionResult } from '@anthropic-ai/claude-agent-sdk';
import { BridgeError, object, uuid, type Session, type Mode } from './types.js';
import { ConfigManager } from './config.js';
import { SessionStore } from './store.js';
import { loadPty, officialQuery, type QueryFactory, type PtyFactory, type PtyProcess, type SdkQuery } from './adapters.js';

interface Deferred<T> {promise: Promise<T>; resolve: (value: T) => void}
function deferred<T>(): Deferred<T> { let resolve!: (value: T) => void; const promise = new Promise<T>(r => {resolve = r;}); return {promise, resolve}; }
interface Lease {kind: Mode; done: Deferred<void>; abort: AbortController; query?: SdkQuery; pty?: PtyProcess; stopping: boolean}
interface Approval {sessionId: string; resolve: (answer: PermissionResult) => void; input: Record<string, unknown>; dispose: () => void}
export class Executor {
  private leases = new Map<string, Lease>();
  private transitions = new Set<string>();
  private approvals = new Map<string, Approval>();
  constructor(readonly store: SessionStore, readonly config: ConfigManager,
    private queryFactory: QueryFactory = officialQuery, private ptyFactory?: PtyFactory, readonly stopTimeoutMs = 5000) {}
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
    this.cancelApprovals(id); this.leases.delete(id);
    this.store.update(id, {status: failed ? 'error' : 'idle'}); this.store.append(id, 'status', {status: failed ? 'error' : 'idle'});
    lease.done.resolve();
  }
  async startMessage(id: string, text: string): Promise<void> {
    const lease = this.acquire(id, 'desktop');
    const s = this.store.get(id), profile = this.config.publicProfile();
    try {
      this.store.append(id, 'user_message', {text});
      const options: Options = {cwd: s.cwd, env: this.config.sdkEnv(), model: profile.model,
        permissionMode: profile.permissionMode, abortController: lease.abort, includePartialMessages: true,
        ...(s.claudeSessionId ? {resume: s.claudeSessionId} : {}),
        ...(profile.claudeExecutable ? {pathToClaudeCodeExecutable: profile.claudeExecutable} : {}),
        mcpServers: {phone: this.config.phoneMcp()}, strictMcpConfig: true,
        canUseTool: (name, input, context) => this.requestApproval(id, name, input, context.signal),
        stderr: data => { this.store.append(id, 'system', {message: data.slice(0, 8192)}); },
      };
      lease.query = await this.queryFactory({prompt: text, options});
      if (lease.stopping) { lease.abort.abort(); lease.query.close(); }
      void this.consume(id, lease);
    } catch (error) {
      this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)});
      this.release(id, lease, true); throw error;
    }
  }
  private async consume(id: string, lease: Lease): Promise<void> {
    let failed = false;
    try { for await (const message of lease.query!) {
      const data = object(message);
      if (data.type === 'result' && data.is_error === true) failed = true;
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
    if (uuid.safeParse(message.session_id).success && this.store.get(id).claudeSessionId !== message.session_id) this.store.update(id, {claudeSessionId: message.session_id as string});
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
  async terminal(id: string): Promise<PtyProcess> {
    const existing = this.leases.get(id);
    if (existing?.kind === 'cli' && existing.pty && !existing.stopping && !this.transitions.has(id)) return existing.pty;
    const lease = this.acquire(id, 'cli');
    try {
      const spawn = this.ptyFactory ?? await loadPty();
      const s = this.store.get(id), profile = this.config.publicProfile(), claudeId = s.claudeSessionId ?? randomUUID();
      const args = [s.claudeSessionId ? '--resume' : '--session-id', claudeId, '--model', profile.model, '--permission-mode', profile.permissionMode,
        '--strict-mcp-config', '--mcp-config', JSON.stringify({mcpServers: {phone: this.config.phoneMcp()}})];
      // Token travels in child environment, not argv/process listings.
      const mcp = this.config.phoneMcp();
      args[args.length - 1] = JSON.stringify({mcpServers: {phone: {...mcp, env: Object.fromEntries(Object.keys(mcp.env).map(key => [key, '$' + '{' + key + '}']))}}});
      const pty = await spawn(profile.claudeExecutable ?? 'claude', args, {cwd: s.cwd, env: this.config.executionEnv(), name: 'xterm-256color', cols: 80, rows: 24});
      lease.pty = pty;
      this.store.update(id, {claudeSessionId: claudeId});
      const data = pty.onData(value => this.store.append(id, 'terminal_output', {data: value.slice(0, 64 * 1024)}));
      const exit = pty.onExit(event => { data.dispose(); exit.dispose(); this.store.append(id, 'terminal_exit', {exitCode: event.exitCode}); this.release(id, lease, event.exitCode !== 0 && !lease.stopping); });
      if (lease.stopping) pty.kill('SIGTERM');
      return pty;
    } catch (error) { this.store.append(id, 'error', {message: error instanceof Error ? error.message : String(error)}); this.release(id, lease, true); throw error; }
  }
  async interrupt(id: string): Promise<void> {
    this.store.get(id); const lease = this.leases.get(id); if (!lease) return;
    lease.stopping = true; this.cancelApprovals(id);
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
  async close(): Promise<void> { await Promise.all([...this.leases.keys()].map(id => this.interrupt(id))); }
}
