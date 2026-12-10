import type { AnthropicStreamEvent, SseEvent } from './types.js';

/** Incremental SSE parser: feed text chunks, get complete events back. */
export class SseParser {
  private buffer = '';
  private event: string | undefined;
  private data: string[] = [];

  push(chunk: string): SseEvent[] {
    this.buffer += chunk;
    const out: SseEvent[] = [];
    let newline: number;
    while ((newline = this.buffer.search(/\r\n|\r|\n/)) !== -1) {
      // A lone trailing '\r' may be the first half of '\r\n'; wait for more input.
      if (this.buffer[newline] === '\r' && newline === this.buffer.length - 1) break;
      const width = this.buffer.startsWith('\r\n', newline) ? 2 : 1;
      const line = this.buffer.slice(0, newline);
      this.buffer = this.buffer.slice(newline + width);
      this.line(line, out);
    }
    return out;
  }

  /** Flush a trailing event that was not terminated by a blank line. */
  end(): SseEvent[] {
    const out: SseEvent[] = [];
    if (this.buffer) { this.line(this.buffer.replace(/\r$/, ''), out); this.buffer = ''; }
    this.dispatch(out);
    return out;
  }

  private line(line: string, out: SseEvent[]) {
    if (line === '') { this.dispatch(out); return; }
    if (line.startsWith(':')) return;
    const colon = line.indexOf(':');
    const field = colon === -1 ? line : line.slice(0, colon);
    let value = colon === -1 ? '' : line.slice(colon + 1);
    if (value.startsWith(' ')) value = value.slice(1);
    if (field === 'event') this.event = value;
    else if (field === 'data') this.data.push(value);
  }

  private dispatch(out: SseEvent[]) {
    if (this.data.length) out.push({event: this.event, data: this.data.join('\n')});
    this.event = undefined;
    this.data = [];
  }
}

/**
 * Parse a byte stream (e.g. a fetch Response body) into SSE events.
 * When `signal` aborts, the underlying stream is cancelled so a pending read settles immediately.
 */
export async function* parseSse(body: ReadableStream<Uint8Array>, signal?: AbortSignal): AsyncGenerator<SseEvent> {
  const parser = new SseParser();
  const decoder = new TextDecoder();
  const reader = body.getReader();
  const onAbort = () => { reader.cancel(signal?.reason).catch(() => {}); };
  if (signal?.aborted) onAbort();
  else signal?.addEventListener('abort', onAbort, {once: true});
  try {
    while (true) {
      const {done, value} = await reader.read();
      if (done) break;
      yield* parser.push(decoder.decode(value, {stream: true}));
    }
    if (signal?.aborted) return;
    yield* parser.push(decoder.decode());
    yield* parser.end();
  } finally {
    signal?.removeEventListener('abort', onAbort);
    // Early exit (consumer stopped iterating): release the upstream connection.
    reader.cancel().catch(() => {});
  }
}

/** Parse a complete SSE text (handy for fixtures). */
export function parseSseText(text: string): SseEvent[] {
  const parser = new SseParser();
  return [...parser.push(text), ...parser.end()];
}

/** Anthropic SSE framing: `event: <type>\ndata: <json>\n\n`. */
export function formatSse(event: AnthropicStreamEvent): string {
  return `event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`;
}
