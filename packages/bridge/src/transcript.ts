import { closeSync, fstatSync, openSync, readSync, readdirSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { object, uuid } from './types.js';

/**
 * Turns typed in the CLI exist only in Claude Code's own transcript
 * (<config>/projects/<project>/<session>.jsonl); the bridge sees raw terminal bytes.
 * These helpers read the transcript so the desktop timeline can show those turns.
 */
export interface TranscriptEvent {type: 'user_message' | 'assistant_message' | 'tool_start' | 'tool_result'; payload: Record<string, unknown>}

function isFile(path: string): boolean { try { return statSync(path).isFile(); } catch { return false; } }

export function claudeConfigDir(env: NodeJS.ProcessEnv): string {
  return env.CLAUDE_CONFIG_DIR || join(env.HOME || homedir(), '.claude');
}

/** Claude Code names project folders after the cwd with every non-alphanumeric character replaced by "-". */
export function findTranscript(env: NodeJS.ProcessEnv, cwd: string, claudeId: string): string | undefined {
  const projects = join(claudeConfigDir(env), 'projects'), name = claudeId + '.jsonl';
  const direct = join(projects, cwd.replace(/[^a-zA-Z0-9]/g, '-'), name);
  if (isFile(direct)) return direct;
  // Long or symlinked paths map to other folder names; the session ID alone is unique.
  let dirs: string[];
  try { dirs = readdirSync(projects); } catch { return undefined; }
  for (const dir of dirs) { const path = join(projects, dir, name); if (isFile(path)) return path; }
  return undefined;
}

export function transcriptSize(path: string | undefined): number {
  if (!path) return 0;
  try { return statSync(path).size; } catch { return 0; }
}

/** Complete JSON lines appended after `offset`. A file shorter than `offset` was rewritten and yields nothing. */
export function readTranscript(path: string, offset: number, progress?: {partial: boolean}): unknown[] {
  const fd = openSync(path, 'r');
  let text: string;
  try {
    const size = fstatSync(fd).size;
    if (progress && size < offset) progress.partial = true;
    if (size <= offset) return [];
    const buffer = Buffer.alloc(size - offset);
    let read = 0;
    while (read < buffer.length) { const n = readSync(fd, buffer, read, buffer.length - read, offset + read); if (!n) break; read += n; }
    if (progress && read !== buffer.length) progress.partial = true;
    text = buffer.subarray(0, read).toString('utf8');
  } finally { closeSync(fd); }
  if (progress && !text.endsWith('\n')) progress.partial = true;
  const entries: unknown[] = [];
  for (const line of text.slice(0, text.lastIndexOf('\n') + 1).split('\n')) {
    if (!line.trim()) continue;
    try { entries.push(JSON.parse(line)); } catch { /* skip a damaged line, keep the rest */ }
  }
  return entries;
}

/** Slash commands and shell escapes are stored as tagged text; show them the way they were typed and hide CLI-internal output. */
function userText(text: string): string | undefined {
  const command = /<command-name>([\s\S]*?)<\/command-name>/.exec(text);
  if (command) {
    const name = command[1]!.trim(), args = /<command-args>([\s\S]*?)<\/command-args>/.exec(text)?.[1]?.trim();
    return (name.startsWith('/') ? name : '/' + name) + (args ? ' ' + args : '');
  }
  const bash = /^<bash-input>([\s\S]*?)<\/bash-input>$/.exec(text.trim());
  if (bash) return '! ' + bash[1]!.trim();
  if (/^<(?:local-command-|command-message|command-args|bash-std|system-reminder)/.test(text.trimStart())) return undefined;
  return text.trim() ? text : undefined;
}

/** Maps main-thread transcript entries to the same events desktop turns produce. */
export function transcriptEvents(entries: unknown[]): TranscriptEvent[] {
  const events: TranscriptEvent[] = [];
  for (const raw of entries) {
    const entry = object(raw);
    if ((entry.type !== 'user' && entry.type !== 'assistant') || entry.isSidechain === true || entry.isMeta === true || entry.isCompactSummary === true) continue;
    const content = object(entry.message).content;
    const blocks = typeof content === 'string' ? [{type: 'text', text: content}] : Array.isArray(content) ? content.map(object) : [];
    const messageId = typeof entry.uuid === 'string' ? {messageId: entry.uuid} : {};
    const texts = blocks.filter(block => block.type === 'text' && typeof block.text === 'string').map(block => block.text as string);
    if (entry.type === 'user') {
      for (const block of blocks) if (block.type === 'tool_result') events.push({type: 'tool_result', payload: {id: block.tool_use_id, content: block.content, isError: block.is_error === true, source: 'cli'}});
      const shown = texts.map(userText).filter((text): text is string => text !== undefined);
      if (shown.length) events.push({type: 'user_message', payload: {text: shown.join('\n'), source: 'cli', ...messageId}});
    } else {
      if (texts.length) events.push({type: 'assistant_message', payload: {text: texts.join('\n'), source: 'cli', ...messageId}});
      for (const block of blocks) if (block.type === 'tool_use') events.push({type: 'tool_start', payload: {id: block.id, name: block.name, input: block.input, source: 'cli'}});
    }
  }
  return events;
}

type Row = Record<string,unknown>;
function cleared(row: Row) {
  return row.type === 'system' && row.subtype === 'local_command' && row.level !== 'error' &&
    row.isSidechain !== true && object(row.commandRun).command === 'clear' &&
    typeof row.content === 'string' && row.content.startsWith('<local-command-stdout>');
}

function segment(rows: Row[]) {
  const hidden = new Set(rows.filter(cleared).map(row => row.parentUuid).filter(Boolean));
  return transcriptEvents(rows.filter(row => !hidden.has(row.uuid)));
}

/** 2.1.337 keeps session_id anchored to the launch ID across repeated clears.
 * history.jsonl records the immediate predecessor, including clear-only runs.
 * A history line is never proof of execution without the local_command receipt. */
export function cliSegments(env: NodeJS.ProcessEnv, cwd: string, root: string, offset: number, started?: number, ended = Date.now()) {
  const config = claudeConfigDir(env);
  const path = findTranscript(env,cwd,root);
  const dir = path ? dirname(path) : join(config,'projects',cwd.replace(/[^a-zA-Z0-9]/g,'-'));
  const progress = {partial: !path && offset > 0};
  const initial = path ? readTranscript(path,offset,progress).map(object) : [];
  const parts: {id:string; events:TranscriptEvent[]; boundary:string}[] = [];
  // A receipt in the original file is enough to retire that context even
  // when the CLI exits before creating a successor transcript.
  const clearIndex = initial.findIndex(r => cleared(r) && r.sessionId === root && r.cwd === cwd);
  parts.push({id:root, events:segment(initial), boundary:''});
  if (started === undefined) return {parts, pending:progress.partial};
  const history = join(config,'history.jsonl');
  const clears = isFile(history) ? readTranscript(history,0).map(object).filter(h =>
    h.project === cwd && h.display === '/clear' && Number(h.timestamp) >= started && Number(h.timestamp) <= ended) : [];
  const candidates = [];
  let names: string[];
  try { names = readdirSync(dir); } catch (e) {
    if ((e as NodeJS.ErrnoException).code !== 'ENOENT') throw e;
    names = [];
  }
  for (const name of names) {
    const id = name.slice(0,-6);
    if (!name.endsWith('.jsonl') || !uuid.safeParse(id).success || id === root) continue;
    const file = join(dir,name);
    // Filesystem timestamps can be rounded down. The receipt below is authoritative.
    if (statSync(file).mtimeMs + 2000 < started) continue;
    const state = {partial:false};
    const rows = readTranscript(file,0,state).map(object);
    const receipt = rows.find(r => cleared(r) && r.cwd === cwd && r.sessionId === id);
    if (!receipt) continue;
    const time = Date.parse(String(receipt.timestamp));
    if (!(time >= started && time <= ended)) continue;
    const links = new Set(rows.filter(r => r.sessionId === id && r.session_id && r.session_id !== id &&
      !r.isSidechain && (r.type === 'assistant' || r.type === 'attachment')).map(r => r.session_id));
    // The local command's timestamp is closest to its history entry. A
    // second command inside the same second must keep its own predecessor.
    const command = rows.find(r => r.uuid === receipt.parentUuid && r.rowSource === 'local');
    const submitted = Date.parse(String(command?.timestamp)) || time;
    const sources = clears.filter(h => Math.abs(Number(h.timestamp)-submitted) < 1000);
    const exact = sources.filter(h => Math.abs(Number(h.timestamp)-submitted) <= 10);
    if (exact.length) sources.splice(0,sources.length,...exact);
    candidates.push({id,rows,time,links,sources,partial:state.partial,boundary:String(receipt.uuid ?? id)});
  }
  let current = root;
  for (const c of candidates.sort((a,b) => a.time-b.time)) {
    const linked = c.links.has(root) || c.links.has(current);
    const fromCurrent = c.sources.some(h => h.sessionId === current);
    if (!linked && (c.links.size || !fromCurrent)) continue;
    if (progress.partial || c.links.size > 1 ||
        (linked && c.sources.length === 1 && !fromCurrent) ||
        (!linked && (c.sources.length !== 1 || candidates.some(other => other !== c && other.sources.includes(c.sources[0]!))))) {
      return {parts,pending:true};
    }
    parts.push({id:c.id,events:segment(c.rows),boundary:c.boundary});
    current = c.id;
    progress.partial = c.partial;
  }
  if (current === root && clearIndex >= 0 && !progress.partial) {
    parts.push({id:root,events:[],boundary:String(initial[clearIndex]!.uuid ?? root + ':' + offset)});
    return {parts,pending:false,fresh:true};
  }
  // A missing successor may still be flushing. Never resume the old context.
  return {parts,pending:progress.partial || clears.some(h => h.sessionId === current)};
}
