import { randomUUID } from 'node:crypto';
import { z } from 'zod';

const replySchema = z.object({
  ok: z.boolean(), taskId: z.string(), callId: z.string(), channel: z.string(),
  result: z.record(z.unknown()).optional(),
  error: z.object({ code: z.string(), message: z.string() }).optional(),
});
export type PhoneReply = z.infer<typeof replySchema>;
export class PhoneRpcError extends Error {
  constructor(readonly code: string, message: string, readonly outcomeUnknown = false) { super(message); }
}
export function loopbackEndpoint(value: string): URL {
  const url = new URL(value);
  if (url.protocol !== 'http:' || !['127.0.0.1', '[::1]', 'localhost'].includes(url.hostname) || url.username || url.password || url.search || url.hash) {
    throw new Error('PHONE_RPC_URL must be an HTTP loopback endpoint without credentials or query');
  }
  return url;
}
export class PhoneClient {
  private readonly endpoint: URL;
  constructor(private readonly options: {url: string; token: string; taskId?: string; timeoutMs?: number}) {
    this.endpoint = loopbackEndpoint(options.url);
    if (options.token.length < 24) throw new Error('PHONE_RPC_TOKEN must have at least 24 characters');
  }
  async call(method: string, params: Record<string, unknown>, signal?: AbortSignal): Promise<PhoneReply> {
    const taskId = this.options.taskId ?? 'mcp-' + process.pid;
    const callId = randomUUID();
    const timeout = AbortSignal.timeout(this.options.timeoutMs ?? 65_000);
    const combined = signal ? AbortSignal.any([signal, timeout]) : timeout;
    let response: Response;
    try {
      response = await fetch(this.endpoint, {
        method: 'POST', redirect: 'error', signal: combined,
        headers: { 'Authorization': 'Bearer ' + this.options.token, 'Content-Type': 'application/json' },
        body: JSON.stringify({ taskId, callId, method, params }),
      });
    } catch {
      throw new PhoneRpcError('OUTCOME_UNKNOWN', 'Native action acknowledgement lost. Observe the device before issuing another action; no automatic retry was performed.', true);
    }
    if (!response.ok) throw new PhoneRpcError('HTTP_' + response.status, 'Native RPC returned HTTP ' + response.status);
    const reader = response.body?.getReader();
    if (!reader) throw new PhoneRpcError('INVALID_REPLY', 'Native RPC reply has no body');
    const chunks: Uint8Array[] = []; let size = 0;
    try {
      while (true) {
        const { done, value } = await reader.read(); if (done) break;
        size += value.byteLength;
        if (size > 12 * 1024 * 1024) { await reader.cancel(); throw new Error('reply limit'); }
        chunks.push(value);
      }
      const reply = replySchema.parse(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      if (reply.taskId !== taskId || reply.callId !== callId) throw new Error('correlation mismatch');
      return reply;
    } catch (error) {
      if (error instanceof PhoneRpcError) throw error;
      throw new PhoneRpcError('INVALID_REPLY', 'Native reply invalid or acknowledgement incomplete; observe before repeating the action.', true);
    } finally { reader.releaseLock(); }
  }
}
