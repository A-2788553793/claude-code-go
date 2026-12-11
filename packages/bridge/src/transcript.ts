import { closeSync, fstatSync, openSync, readSync, readdirSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { object } from './types.js';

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
export function readTranscript(path: string, offset: number): unknown[] {
  const fd = openSync(path, 'r');
  let text: string;
  try {
    const size = fstatSync(fd).size;
    if (size <= offset) return [];
    const buffer = Buffer.alloc(size - offset);
    let read = 0;
    while (read < buffer.length) { const n = readSync(fd, buffer, read, buffer.length - read, offset + read); if (!n) break; read += n; }
    text = buffer.subarray(0, read).toString('utf8');
  } finally { closeSync(fd); }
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
