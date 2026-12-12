import { EventEmitter } from 'node:events';
import { randomUUID } from 'node:crypto';
import { closeSync, existsSync, fsyncSync, mkdirSync, openSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { z } from 'zod';
import { BridgeError, eventSchema, sessionSchema, type Session, type BridgeEvent, type Mode } from './types.js';
import { Redactor } from './security.js';

function durableWrite(path: string, data: string): void {
  const temp = path + '.tmp';
  const fd = openSync(temp, 'w', 0o600);
  try { writeFileSync(fd, data); fsyncSync(fd); } finally { closeSync(fd); }
  renameSync(temp, path);
}
/** Lock files owned by stores in this process; a same-PID lock outside this set is stale (Android PID reuse). */
const heldLocks = new Set<string>();
/** Auto titles keep the first line of the first user message, shortened for the session list. */
export function titleFromMessage(text: string): string {
  const line = text.trim().split(/\r?\n/, 1)[0]!.replace(/\s+/g, ' ');
  return line.length > 40 ? line.slice(0, 39) + '…' : line;
}
export interface StoreOptions {
  /** Batching window for event and index writes. Each flush does one append and one fsync per file. */
  flushIntervalMs?: number;
}
export class SessionStore {
  readonly emitter = new EventEmitter();
  private sessions = new Map<string, Session>();
  private events = new Map<string, BridgeEvent[]>();
  private sequences = new Map<string, number>();
  /** Serialized events not yet appended to disk, per session. */
  private pending = new Map<string, string[]>();
  /** Number of event lines currently in each session file; compaction rewrites only when it doubles maxEvents. */
  private fileLines = new Map<string, number>();
  private indexDirty = false;
  private flushTimer?: ReturnType<typeof setTimeout>;
  private readonly flushIntervalMs: number;
  private lockPath: string;
  private closed = false;
  constructor(readonly stateDir: string, readonly redactor: Redactor, readonly maxEvents = 2000, options: StoreOptions = {}) {
    this.flushIntervalMs = options.flushIntervalMs ?? 200;
    mkdirSync(stateDir, {recursive: true, mode: 0o700});
    mkdirSync(join(stateDir, 'events'), {recursive: true, mode: 0o700});
    this.lockPath = resolve(stateDir, 'bridge.lock');
    this.lock();
    try { this.load(); } catch (error) { this.close(); throw error; }
    this.emitter.setMaxListeners(0);
  }
  private lock(): void {
    for (let attempt = 0; attempt < 2; attempt++) {
      try { writeFileSync(this.lockPath, String(process.pid), {flag: 'wx', mode: 0o600}); heldLocks.add(this.lockPath); return; }
      catch (error) { if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error; }
      if (this.lockOwnerAlive()) break;
      try { unlinkSync(this.lockPath); } catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error; }
    }
    throw new BridgeError('STATE_LOCKED', 'Another bridge owns this state directory', 409);
  }
  /** A lock is live only when its PID is valid, running, signalable and (where /proc exists) a Node process. */
  private lockOwnerAlive(): boolean {
    let raw: string;
    try { raw = readFileSync(this.lockPath, 'utf8').trim(); } catch { return false; }
    if (!/^\d{1,10}$/.test(raw)) return false;
    const pid = Number(raw);
    if (!Number.isSafeInteger(pid) || pid <= 0) return false;
    if (pid === process.pid) return heldLocks.has(this.lockPath);
    // ESRCH: gone. EPERM: another user's process reusing the PID, never a bridge sharing our private state.
    try { process.kill(pid, 0); } catch { return false; }
    try {
      const cmdline = readFileSync('/proc/' + pid + '/cmdline', 'utf8').replace(/\0/g, ' ');
      return /node|bridge|main\.js/i.test(cmdline);
    } catch { return true; }
  }
  private get indexPath(): string { return join(this.stateDir, 'sessions.json'); }
  private eventPath(id: string): string { return join(this.stateDir, 'events', id + '.jsonl'); }
  private load(): void {
    if (!existsSync(this.indexPath)) return;
    const sessions = z.array(sessionSchema).parse(JSON.parse(readFileSync(this.indexPath, 'utf8')));
    for (const s of sessions) {
      this.sessions.set(s.id, s);
      const path = this.eventPath(s.id);
      const raw = existsSync(path) ? readFileSync(path, 'utf8') : '';
      const complete = raw.slice(0, raw.lastIndexOf('\n') + 1);
      if (complete.length !== raw.length) durableWrite(path, complete);
      const events = complete.split('\n').filter(Boolean).map(line => eventSchema.parse(JSON.parse(line)));
      let previous = 0;
      for (const e of events) {
        if (e.sessionId !== s.id || e.seq <= previous) throw new Error('Invalid persisted event sequence');
        previous = e.seq;
      }
      this.events.set(s.id, events.slice(-this.maxEvents)); this.sequences.set(s.id, previous); this.fileLines.set(s.id, events.length);
      if (s.status === 'running') {
        s.status = 'error'; s.updatedAt = new Date().toISOString();
        this.append(s.id, 'status', {status: 'error'});
      }
    }
    this.persist(); this.flush();
  }
  private persist(): void { this.indexDirty = true; this.schedule(); }
  private schedule(): void {
    if (this.closed || this.flushTimer) return;
    this.flushTimer = setTimeout(() => { this.flushTimer = undefined; this.flush(); }, this.flushIntervalMs);
    this.flushTimer.unref?.();
  }
  /** Write all batched events and the session index. Safe to call at any time. */
  flush(): void {
    if (this.flushTimer) { clearTimeout(this.flushTimer); this.flushTimer = undefined; }
    for (const [id, lines] of this.pending) {
      this.pending.delete(id);
      if (!this.sessions.has(id) || !lines.length) continue;
      const total = (this.fileLines.get(id) ?? 0) + lines.length;
      if (total > Math.max(this.maxEvents * 2, this.maxEvents + 64)) {
        // Memory holds the newest maxEvents events, which already include the pending lines.
        const kept = this.events.get(id) ?? [];
        durableWrite(this.eventPath(id), kept.map(value => JSON.stringify(value)).join('\n') + '\n');
        this.fileLines.set(id, kept.length);
        continue;
      }
      const fd = openSync(this.eventPath(id), 'a', 0o600);
      try { writeFileSync(fd, lines.join('')); fsyncSync(fd); } finally { closeSync(fd); }
      this.fileLines.set(id, total);
    }
    if (this.indexDirty) { this.indexDirty = false; durableWrite(this.indexPath, JSON.stringify([...this.sessions.values()]) + '\n'); }
  }
  list(): Session[] { return [...this.sessions.values()].map(s => ({...s})).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)); }
  get(id: string): Session {
    const s = this.sessions.get(id);
    if (!s) throw new BridgeError('SESSION_NOT_FOUND', 'Session does not exist', 404);
    return {...s};
  }
  /** Without a title the session is auto-titled from its first user message. */
  defaults: () => Pick<Session,'model'|'permissionMode'> = () => ({});
  create(cwd: string, mode: Mode, title?: string): Session {
    const now = new Date().toISOString();
    const explicit = title?.trim() ? this.redactor.text(title.trim()) : undefined;
    const s: Session = {...this.defaults(), id: randomUUID(), cwd, mode, title: explicit ?? '', ...(explicit ? {} : {autoTitle: true}), status: 'idle', createdAt: now, updatedAt: now};
    this.sessions.set(s.id, s); this.events.set(s.id, []); this.sequences.set(s.id, 0); this.fileLines.set(s.id, 0); this.persist();
    this.append(s.id, 'session_updated', {session: s}); return {...s};
  }
  update(id: string, patch: Partial<Pick<Session, 'mode' | 'status' | 'claudeSessionId' | 'claudeSessionConfirmed' | 'title' | 'model' | 'previousModel' | 'permissionMode' | 'autoTitle' | 'transcriptStarted' | 'transcriptEnded' | 'transcriptOffset'>>): Session {
    const s = {...this.get(id), ...patch, updatedAt: new Date().toISOString()};
    sessionSchema.parse(s); this.sessions.set(id, s); this.persist();
    this.append(id, 'session_updated', {session: s}); return {...s};
  }
  rename(id: string, title: string): Session { return this.update(id, {title: this.redactor.text(title.trim()), autoTitle: false}); }
  /** Applies the first-message title once for sessions created without a title. */
  autoTitle(id: string, text: string): void {
    const s = this.get(id), title = titleFromMessage(text);
    if (s.autoTitle && title) this.update(id, {title: this.redactor.text(title), autoTitle: false});
  }
  delete(id: string): void {
    this.get(id);
    this.sessions.delete(id); this.events.delete(id); this.sequences.delete(id); this.pending.delete(id); this.fileLines.delete(id);
    this.emitter.removeAllListeners(id);
    try { unlinkSync(this.eventPath(id)); } catch (error) { if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error; }
    this.persist();
  }
  append(id: string, type: string, payload: Record<string, unknown>): BridgeEvent {
    this.get(id);
    let safe = this.redactor.value(payload);
    if (Buffer.byteLength(JSON.stringify(safe)) > 1024 * 1024) safe = {message: 'Event payload exceeded 1 MiB limit', truncated: true};
    const e: BridgeEvent = {seq: (this.sequences.get(id) ?? 0) + 1, sessionId: id, type, payload: safe, ts: new Date().toISOString()};
    this.sequences.set(id, e.seq);
    const events = this.events.get(id) ?? []; events.push(e);
    if (events.length > this.maxEvents) events.splice(0, events.length - this.maxEvents);
    this.events.set(id, events);
    const lines = this.pending.get(id) ?? []; lines.push(JSON.stringify(e) + '\n'); this.pending.set(id, lines);
    this.schedule();
    this.emitter.emit(id, e); return e;
  }
  replay(id: string, after = 0): {events: BridgeEvent[]; latestSeq: number; truncated?: boolean} {
    this.get(id); const events = this.events.get(id) ?? [];
    return {events: events.filter(e => e.seq > after), latestSeq: this.sequences.get(id) ?? 0,
      ...(events.length && after < events[0].seq - 1 ? {truncated: true} : {})};
  }
  close(): void {
    if (this.closed) return;
    try { this.flush(); } finally {
      this.closed = true; this.emitter.removeAllListeners();
      if (heldLocks.delete(this.lockPath) && existsSync(this.lockPath) && readFileSync(this.lockPath, 'utf8') === String(process.pid)) unlinkSync(this.lockPath);
    }
  }
}
