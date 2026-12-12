import { timingSafeEqual, createHash } from 'node:crypto';
import { BridgeError } from './types.js';

export class Redactor {
  private secrets = new Set<string>();
  constructor(values: (string | undefined)[] = []) { values.forEach(v => this.add(v)); }
  add(value: string | undefined): void { if (value) this.secrets.add(value); }
  remove(value: string): void { this.secrets.delete(value); }
  text(value: string): string {
    let text = value;
    for (const secret of [...this.secrets].sort((a, b) => b.length - a.length)) text = text.split(secret).join('[REDACTED]');
    return text.replace(/(Bearer\s+)[^\s"',}]+/gi, '$1[REDACTED]')
      .replace(/((?:api[_-]?key|auth[_-]?token|credential|password|secret)\s*["']?\s*[:=]\s*["']?)[^\s"',}]+/gi, '$1[REDACTED]')
      .replace(/\bsk-(?:ant-)?[a-zA-Z0-9_-]+/g, '[REDACTED]');
  }
  value<T>(value: T): T {
    const visit = (item: unknown): unknown => {
      if (typeof item === 'string') return this.text(item);
      if (Array.isArray(item)) return item.map(visit);
      if (item && typeof item === 'object') return Object.fromEntries(Object.entries(item).map(([key, v]) =>
        [key, /credential|authorization|api[_-]?key|auth[_-]?token|password|secret|PHONE_RPC_TOKEN|BRIDGE_TOKEN/i.test(key) ? '[REDACTED]' : visit(v)]));
      return item;
    };
    return visit(value) as T;
  }
}
export function authenticated(header: string | undefined, token: string): boolean {
  if (!header || !header.startsWith('Bearer ')) return false;
  const hash = (v: string) => createHash('sha256').update(v).digest();
  return timingSafeEqual(hash(header.slice(7)), hash(token));
}
export function checkOrigin(origin: string | undefined): void {
  if (!origin) return;
  try {
    const url = new URL(origin);
    if (['http:', 'https:'].includes(url.protocol) && ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname) && !url.username && !url.password && url.pathname === '/' && !url.search && !url.hash) return;
  } catch { /* invalid origin */ }
  throw new BridgeError('ORIGIN_DENIED', 'Origin is not a loopback origin', 403);
}
