import { EventEmitter } from 'node:events';
import { randomUUID } from 'node:crypto';
import { appendFileSync, closeSync, existsSync, fsyncSync, mkdirSync, openSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { z } from 'zod';
import { BridgeError, eventSchema, sessionSchema, type Session, type BridgeEvent, type Mode } from './types.js';
import { Redactor } from './security.js';

function durableWrite(path: string, data: string): void {
  const temp = path + '.tmp';
  const fd = openSync(temp, 'w', 0o600);
  try { writeFileSync(fd, data); fsyncSync(fd); } finally { closeSync(fd); }
  renameSync(temp, path);
}
export class SessionStore {
  readonly emitter = new EventEmitter();
  private sessions = new Map<string, Session>();
  private events = new Map<string, BridgeEvent[]>();
  private sequences = new Map<string, number>();
  private lockPath: string;
  private closed = false;
  constructor(readonly stateDir: string, readonly redactor: Redactor, readonly maxEvents = 2000) {
    mkdirSync(stateDir, {recursive: true, mode: 0o700});
    mkdirSync(join(stateDir, 'events'), {recursive: true, mode: 0o700});
    this.lockPath = join(stateDir, 'bridge.lock');
    this.lock();
    try { this.load(); } catch (error) { this.close(); throw error; }
    this.emitter.setMaxListeners(0);
  }
  private lock(): void {
    try { writeFileSync(this.lockPath, String(process.pid), {flag: 'wx', mode: 0o600}); }
    catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'EEXIST') throw error;
      const pid = Number(readFileSync(this.lockPath, 'utf8'));
      let live = !Number.isSafeInteger(pid) || pid <= 0;
      if (!live) { try { process.kill(pid, 0); live = true; } catch (e) { if ((e as NodeJS.ErrnoException).code !== 'ESRCH') live = true; } }
      if (live) throw new BridgeError('STATE_LOCKED', 'Another bridge owns this state directory', 409);
      unlinkSync(this.lockPath);
      writeFileSync(this.lockPath, String(process.pid), {flag: 'wx', mode: 0o600});
    }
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
      this.events.set(s.id, events.slice(-this.maxEvents)); this.sequences.set(s.id, previous);
      if (s.status === 'running') {
        s.status = 'error'; s.updatedAt = new Date().toISOString();
        this.append(s.id, 'system', {message: 'Bridge restarted; prior executor state is unknown. Inspect running Claude processes before resuming explicitly.'});
        this.append(s.id, 'status', {status: 'error'});
      }
    }
    this.persist();
  }
  private persist(): void { durableWrite(this.indexPath, JSON.stringify([...this.sessions.values()]) + '\n'); }
  list(): Session[] { return [...this.sessions.values()].map(s => ({...s})).sort((a, b) => b.updatedAt.localeCompare(a.updatedAt)); }
  get(id: string): Session {
    const s = this.sessions.get(id);
    if (!s) throw new BridgeError('SESSION_NOT_FOUND', 'Session does not exist', 404);
    return {...s};
  }
  create(cwd: string, mode: Mode, title = 'New session'): Session {
    const now = new Date().toISOString();
    const s: Session = {id: randomUUID(), cwd, mode, title: this.redactor.text(title), status: 'idle', createdAt: now, updatedAt: now};
    this.sessions.set(s.id, s); this.events.set(s.id, []); this.sequences.set(s.id, 0); this.persist();
    this.append(s.id, 'session_updated', {session: s}); return {...s};
  }
  update(id: string, patch: Partial<Pick<Session, 'mode' | 'status' | 'claudeSessionId'>>): Session {
    const s = {...this.get(id), ...patch, updatedAt: new Date().toISOString()};
    sessionSchema.parse(s); this.sessions.set(id, s); this.persist();
    this.append(id, 'session_updated', {session: s}); return {...s};
  }
  append(id: string, type: string, payload: Record<string, unknown>): BridgeEvent {
    this.get(id);
    let safe = this.redactor.value(payload);
    if (Buffer.byteLength(JSON.stringify(safe)) > 1024 * 1024) safe = {message: 'Event payload exceeded 1 MiB limit', truncated: true};
    const e: BridgeEvent = {seq: (this.sequences.get(id) ?? 0) + 1, sessionId: id, type, payload: safe, ts: new Date().toISOString()};
    const fd = openSync(this.eventPath(id), 'a', 0o600);
    try { appendFileSync(fd, JSON.stringify(e) + '\n'); fsyncSync(fd); } finally { closeSync(fd); }
    this.sequences.set(id, e.seq);
    const events = this.events.get(id) ?? []; events.push(e);
    if (events.length > this.maxEvents) {
      events.splice(0, events.length - this.maxEvents);
      durableWrite(this.eventPath(id), events.map(value => JSON.stringify(value)).join('\n') + '\n');
    }
    this.events.set(id, events); this.emitter.emit(id, e); return e;
  }
  replay(id: string, after = 0): {events: BridgeEvent[]; latestSeq: number; truncated?: boolean} {
    this.get(id); const events = this.events.get(id) ?? [];
    return {events: events.filter(e => e.seq > after), latestSeq: this.sequences.get(id) ?? 0,
      ...(events.length && after < events[0].seq - 1 ? {truncated: true} : {})};
  }
  close(): void {
    if (this.closed) return;
    this.closed = true; this.emitter.removeAllListeners();
    if (existsSync(this.lockPath) && readFileSync(this.lockPath, 'utf8') === String(process.pid)) unlinkSync(this.lockPath);
  }
}
