import { systemText } from './common.js';
import type { AnthropicRequest } from './types.js';

const IMAGE_TOKENS = 1600;
const BINARY_DOCUMENT_TOKENS = 3000;

/** Count characters of a content value, replacing binary payloads by a fixed token cost. */
function measure(value: unknown, acc: {chars: number; tokens: number}): void {
  if (typeof value === 'string') { acc.chars += value.length; return; }
  if (Array.isArray(value)) { for (const v of value) measure(v, acc); return; }
  if (!value || typeof value !== 'object') return;
  const obj = value as Record<string, unknown>;
  const source = obj.source as {type?: string} | undefined;
  if (obj.type === 'image') { acc.tokens += IMAGE_TOKENS; return; }
  if (obj.type === 'document' && source?.type === 'base64') { acc.tokens += BINARY_DOCUMENT_TOKENS; return; }
  for (const [key, v] of Object.entries(obj)) {
    if (key === 'type' || key === 'role' || key === 'id' || key === 'tool_use_id' || key === 'cache_control') continue;
    if (key === 'input' && typeof v === 'object') { acc.chars += JSON.stringify(v ?? {}).length; continue; }
    measure(v, acc);
  }
}

/** Rough local token estimate (≈4 chars/token) for /v1/messages/count_tokens. */
export function estimateTokens(req: Partial<AnthropicRequest>): number {
  const acc = {chars: 0, tokens: 0};
  acc.chars += systemText(req.system).length;
  measure(req.messages ?? [], acc);
  if (Array.isArray(req.tools)) acc.chars += JSON.stringify(req.tools).length;
  return acc.tokens + Math.ceil(acc.chars / 4);
}
