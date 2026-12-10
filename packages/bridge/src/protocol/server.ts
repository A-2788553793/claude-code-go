// Loopback HTTP server that speaks Anthropic Messages to the CLI and OpenAI upstream.
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import { messageToStreamEvents, newMessageId, parseToolArguments } from './builder.js';
import { chatResponseToAnthropic, chatStreamToAnthropic, toChatRequest } from './chat.js';
import { anthropicError, mapError, redact, statusForErrorType, upstreamErrorMessage, type AnthropicErrorBody } from './errors.js';
import { responsesResponseToAnthropic, responsesStreamToAnthropic, toResponsesRequest } from './responses.js';
import { formatSse, parseSse } from './sse.js';
import { estimateTokens } from './tokens.js';
import type { AnthropicMessage, AnthropicRequest, AnthropicResponseBlock, AnthropicStreamEvent, StopReason, UpstreamProtocol } from './types.js';

export interface AdapterOptions {
  protocol: UpstreamProtocol;
  /** Upstream base URL without trailing `/v1` or `/`; the adapter appends `/v1/chat/completions` or `/v1/responses`. */
  baseUrl: string;
  /** Sent upstream as `Authorization: Bearer <credential>`. Never logged or echoed. */
  credential: string;
  /** Injectable fetch (tests). */
  fetch?: typeof fetch;
  /** Listen host, default 127.0.0.1. */
  host?: string;
}

export interface ProtocolAdapter {
  /** Use as ANTHROPIC_BASE_URL, e.g. `http://127.0.0.1:53111`. */
  url: string;
  /** Use as ANTHROPIC_API_KEY; required on every request via `x-api-key` or `Authorization: Bearer`. */
  token: string;
  close(): Promise<void>;
  /** Swap upstream settings; applies to requests that start afterwards. */
  update(opts: Omit<AdapterOptions, 'fetch' | 'host'>): void;
}

export const MAX_BODY_BYTES = 32 * 1024 * 1024;
const sseHeaders = {'content-type': 'text/event-stream; charset=utf-8', 'cache-control': 'no-cache', connection: 'keep-alive', 'x-accel-buffering': 'no'};

interface UpstreamConfig { protocol: UpstreamProtocol; baseUrl: string; credential: string }

export function normalizeBaseUrl(baseUrl: string): string {
  let url = String(baseUrl ?? '').trim();
  while (url.endsWith('/')) url = url.slice(0, -1);
  if (url.endsWith('/v1')) url = url.slice(0, -3);
  const parsed = new URL(url); // throws on garbage
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') throw new Error('Upstream baseUrl must be http(s)');
  return url;
}

function validate(opts: Omit<AdapterOptions, 'fetch' | 'host'>): UpstreamConfig {
  if (opts.protocol !== 'openai-chat' && opts.protocol !== 'openai-responses') throw new Error(`Unsupported upstream protocol: ${String(opts.protocol)}`);
  return {protocol: opts.protocol, baseUrl: normalizeBaseUrl(opts.baseUrl), credential: String(opts.credential ?? '')};
}

export function upstreamUrl(config: Pick<UpstreamConfig, 'protocol' | 'baseUrl'>): string {
  return config.baseUrl + (config.protocol === 'openai-chat' ? '/v1/chat/completions' : '/v1/responses');
}

function digest(value: string): Buffer { return createHash('sha256').update(value).digest(); }

/** Timing-safe check of `x-api-key` or `Authorization: Bearer`. */
export function isAuthorized(headers: IncomingMessage['headers'], token: string): boolean {
  const expected = digest(token);
  const candidates: string[] = [];
  const apiKey = headers['x-api-key'];
  if (typeof apiKey === 'string') candidates.push(apiKey.trim());
  const auth = headers.authorization;
  if (typeof auth === 'string') { const m = /^Bearer\s+(.+)$/i.exec(auth.trim()); if (m) candidates.push(m[1].trim()); }
  let ok = false;
  for (const c of candidates) ok = timingSafeEqual(digest(c), expected) || ok;
  return ok;
}

class BodyTooLarge extends Error {}

function readBody(req: IncomingMessage, limit: number): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const declared = Number(req.headers['content-length']);
    if (Number.isFinite(declared) && declared > limit) { reject(new BodyTooLarge()); return; }
    const chunks: Buffer[] = [];
    let size = 0;
    req.on('data', (chunk: Buffer) => {
      size += chunk.length;
      if (size > limit) { req.removeAllListeners('data'); req.pause(); reject(new BodyTooLarge()); return; }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function sendJson(res: ServerResponse, status: number, body: unknown, headers: Record<string, string> = {}): void {
  if (res.headersSent) { res.end(); return; }
  const text = JSON.stringify(body);
  res.writeHead(status, {'content-type': 'application/json', 'content-length': Buffer.byteLength(text), ...headers});
  res.end(text);
}

function sendError(res: ServerResponse, status: number, body: AnthropicErrorBody, headers: Record<string, string> = {}): void {
  sendJson(res, status, body, headers);
}

/** Write with backpressure: resolves once the chunk is flushed or the client is gone. */
function write(res: ServerResponse, chunk: string): Promise<void> {
  if (res.destroyed || res.writableEnded) return Promise.resolve();
  if (res.write(chunk)) return Promise.resolve();
  return new Promise(resolve => {
    const done = () => { res.off('drain', done); res.off('close', done); resolve(); };
    res.on('drain', done);
    res.on('close', done);
  });
}

/** Fold Anthropic stream events into a complete message (used when upstream streams a non-stream request). */
export async function streamToMessage(events: AsyncIterable<AnthropicStreamEvent>, model: string): Promise<AnthropicMessage | AnthropicErrorBody> {
  const content: (AnthropicResponseBlock & {json?: string})[] = [];
  const message: AnthropicMessage = {id: newMessageId(), type: 'message', role: 'assistant', model, content: [], stop_reason: 'end_turn', stop_sequence: null, usage: {input_tokens: 0, output_tokens: 0}};
  for await (const e of events) {
    if (e.type === 'error') return {type: 'error', error: e.error as AnthropicErrorBody['error']};
    if (e.type === 'message_start') { const m = e.message as AnthropicMessage; message.id = m.id; message.usage = {...m.usage}; }
    else if (e.type === 'content_block_start') content[e.index as number] = {...(e.content_block as AnthropicResponseBlock)};
    else if (e.type === 'content_block_delta') {
      const block = content[e.index as number];
      const delta = e.delta as {type: string; text?: string; partial_json?: string};
      if (block?.type === 'text' && delta.type === 'text_delta') block.text += delta.text ?? '';
      if (block?.type === 'tool_use' && delta.type === 'input_json_delta') block.json = (block.json ?? '') + (delta.partial_json ?? '');
    } else if (e.type === 'message_delta') {
      message.stop_reason = (e.delta as {stop_reason: StopReason}).stop_reason;
      message.usage = {...message.usage, ...(e.usage as object)};
    }
  }
  message.content = content.filter(Boolean).map(({json, ...block}) => block.type === 'tool_use' ? {...block, input: parseToolArguments(json ?? '')} : block);
  return message;
}

export async function startProtocolAdapter(opts: AdapterOptions): Promise<ProtocolAdapter> {
  let config = validate(opts);
  const fetchImpl = opts.fetch ?? globalThis.fetch;
  const host = opts.host ?? '127.0.0.1';
  const token = randomBytes(32).toString('hex');

  async function handleMessages(req: IncomingMessage, res: ServerResponse, raw: Buffer): Promise<void> {
    let body: AnthropicRequest;
    try { body = JSON.parse(raw.toString('utf8')) as AnthropicRequest; }
    catch { sendError(res, 400, anthropicError('invalid_request_error', 'Request body is not valid JSON')); return; }
    if (!body || typeof body !== 'object' || typeof body.model !== 'string' || !Array.isArray(body.messages)) {
      sendError(res, 400, anthropicError('invalid_request_error', 'Request must include a model string and a messages array'));
      return;
    }
    const upstream = config; // snapshot: update() only affects later requests
    const stream = body.stream === true;
    const payload = upstream.protocol === 'openai-chat' ? toChatRequest(body) : toResponsesRequest(body);
    const controller = new AbortController();
    res.on('close', () => { if (!res.writableFinished) controller.abort(); });

    const headers: Record<string, string> = {'content-type': 'application/json', accept: stream ? 'text/event-stream' : 'application/json'};
    if (upstream.credential) headers.authorization = `Bearer ${upstream.credential}`;
    let response: Response;
    try {
      response = await fetchImpl(upstreamUrl(upstream), {method: 'POST', headers, body: JSON.stringify(payload), signal: controller.signal});
    } catch (error) {
      if (controller.signal.aborted) return;
      const message = error instanceof Error ? (error.cause instanceof Error ? `${error.message}: ${error.cause.message}` : error.message) : String(error);
      sendError(res, 502, anthropicError('api_error', redact(`Upstream request failed: ${message}`, upstream.credential)));
      return;
    }

    if (!response.ok) {
      const text = await response.text().catch(() => '');
      const mapped = mapError(response.status, redact(upstreamErrorMessage(text, `Upstream returned HTTP ${response.status}`), upstream.credential), response.headers);
      sendError(res, mapped.status, mapped.body, mapped.headers);
      return;
    }

    const isSse = (response.headers.get('content-type') ?? '').includes('text/event-stream');
    const ctx = {model: body.model, inputTokens: estimateTokens(body)};
    const convert = upstream.protocol === 'openai-chat' ? chatStreamToAnthropic : responsesStreamToAnthropic;

    if (!isSse) {
      let json: unknown;
      try { json = await response.json(); }
      catch {
        if (controller.signal.aborted) return;
        sendError(res, 502, anthropicError('api_error', 'Upstream returned an invalid JSON body'));
        return;
      }
      const message = upstream.protocol === 'openai-chat' ? chatResponseToAnthropic(json, body.model) : responsesResponseToAnthropic(json, body.model);
      if (!stream) { sendJson(res, 200, message); return; }
      // Upstream ignored stream:true; replay the full message as Anthropic events.
      res.writeHead(200, sseHeaders);
      for (const event of messageToStreamEvents(message)) await write(res, formatSse(event));
      res.end();
      return;
    }

    if (!response.body) { sendError(res, 502, anthropicError('api_error', 'Upstream returned an empty body')); return; }
    const events = convert(parseSse(response.body, controller.signal), ctx);

    if (!stream) {
      const result = await streamToMessage(events, body.model);
      if (controller.signal.aborted) return;
      if (result.type === 'error') sendError(res, statusForErrorType(result.error.type), result);
      else sendJson(res, 200, result);
      return;
    }

    res.writeHead(200, sseHeaders);
    for await (const event of events) {
      if (res.destroyed) break; // breaking returns the generator, which cancels the upstream body
      await write(res, formatSse(event));
    }
    if (!res.destroyed) res.end();
  }

  async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    if (!isAuthorized(req.headers, token)) {
      req.resume();
      sendError(res, 401, anthropicError('authentication_error', 'Invalid or missing API key for the local protocol adapter'));
      return;
    }
    const path = new URL(req.url ?? '/', 'http://adapter.local').pathname.replace(/\/+$/, '');
    const route = req.method === 'POST' && (path === '/v1/messages' || path === '/v1/messages/count_tokens') ? path : undefined;
    if (!route) {
      req.resume();
      sendError(res, 404, anthropicError('not_found_error', `No route for ${req.method} ${path || '/'}`));
      return;
    }
    let raw: Buffer;
    try { raw = await readBody(req, MAX_BODY_BYTES); }
    catch (error) {
      if (error instanceof BodyTooLarge) {
        sendError(res, 413, anthropicError('request_too_large', `Request body exceeds ${MAX_BODY_BYTES} bytes`), {connection: 'close'});
        res.on('finish', () => req.destroy());
      } else res.destroy();
      return;
    }
    if (route === '/v1/messages/count_tokens') {
      let body: AnthropicRequest;
      try { body = JSON.parse(raw.toString('utf8')) as AnthropicRequest; }
      catch { sendError(res, 400, anthropicError('invalid_request_error', 'Request body is not valid JSON')); return; }
      sendJson(res, 200, {input_tokens: estimateTokens(body ?? {})});
      return;
    }
    await handleMessages(req, res, raw);
  }

  const server = createServer((req, res) => {
    handle(req, res).catch(error => {
      const message = redact(error instanceof Error ? error.message : String(error), config.credential);
      if (!res.headersSent) sendError(res, 500, anthropicError('api_error', `Protocol adapter failure: ${message}`));
      else if (!res.destroyed) res.end();
    });
  });

  await new Promise<void>((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, host, () => { server.off('error', reject); resolve(); });
  });
  const {port} = server.address() as AddressInfo;
  const urlHost = host.includes(':') ? `[${host}]` : host;

  return {
    url: `http://${urlHost}:${port}`,
    token,
    update(next) { config = validate(next); },
    close() {
      return new Promise<void>(resolve => {
        server.close(() => resolve());
        server.closeAllConnections();
      });
    },
  };
}
