import { Redactor } from './security.js';

export interface UpstreamFailure {
  code: string; category: string; status: number; message: string; address: string;
  elapsedMs: number; attempt: number; time: string;
}
export function diagnose(message: string, status = 0, address = '', elapsedMs = 0, attempt = 1, secret = ''): UpstreamFailure {
  status ||= Number(message.match(/\b([45]\d\d)\b/)?.[1] ?? 0);
  const code = /<!doctype html|<html\b|text\/html/i.test(message) ? 'RELAY_HTML'
    : status >= 400 ? 'HTTP_' + status
    : /ENOTFOUND|EAI_AGAIN|DNS/i.test(message) ? 'NET_DNS'
    : /ECONNREFUSED/i.test(message) ? 'NET_REFUSED'
    : /timed? ?out|ETIMEDOUT|timeout/i.test(message) ? 'NET_TIMEOUT'
    : /certificate|CERT_|TLS|SSL/i.test(message) ? 'NET_TLS'
    : /invalid JSON|bad JSON/i.test(message) ? 'RELAY_BAD_JSON'
    : /stream cut|terminated|ECONNRESET|premature close/i.test(message) ? 'STREAM_CUT' : 'UNKNOWN';
  const category = /quota|balance|余额|额度|insufficient.credit/i.test(message) ? 'quota'
    : code.startsWith('HTTP_5') && status !== 529 ? 'HTTP_5xx' : code;
  const clean = new Redactor([secret]);
  return {code, category, status, message: clean.text(message).slice(0,2000), address: clean.text(address.split('?')[0]!),
    elapsedMs, attempt, time: new Date().toISOString()};
}
export class Diagnostics {
  readonly requests: (Pick<UpstreamFailure,'time'|'status'|'elapsedMs'|'code'> & {path:string})[] = [];
  private attempts = new Map<string,number>();
  onFailure?: (session: string, failure: UpstreamFailure) => void;
  reset(id: string) { this.attempts.delete(id); }
  record(id: string | undefined, address: string, start: number, status: number, error?: string, secret?: string) {
    const elapsedMs = Date.now()-start, time = new Date().toISOString();
    const attempt = id ? (this.attempts.get(id) ?? 0)+1 : 1;
    const failure = error !== undefined ? diagnose(error,status,address,elapsedMs,attempt,secret) : undefined;
    const path = new Redactor([secret]).text(new URL(address).pathname);
    this.requests.unshift({time, status, path, elapsedMs, code: failure?.code ?? ''});
    if (this.requests.length > 50) this.requests.pop();
    if (id && failure) { this.attempts.set(id,attempt); this.onFailure?.(id,failure); }
    else if (id) this.reset(id);
  }
}
