export type AnthropicErrorType =
  | 'invalid_request_error' | 'authentication_error' | 'permission_error' | 'not_found_error'
  | 'request_too_large' | 'rate_limit_error' | 'api_error' | 'overloaded_error';

export interface AnthropicErrorBody { type: 'error'; error: {type: AnthropicErrorType; message: string} }

export interface MappedError {
  status: number;
  body: AnthropicErrorBody;
  headers: Record<string, string>;
}

export function anthropicError(type: AnthropicErrorType, message: string): AnthropicErrorBody {
  return {type: 'error', error: {type, message}};
}

/** Anthropic error type for an HTTP status. */
export function errorTypeForStatus(status: number): AnthropicErrorType {
  switch (status) {
    case 400: return 'invalid_request_error';
    case 401: return 'authentication_error';
    case 403: return 'permission_error';
    case 404: return 'not_found_error';
    case 413: return 'request_too_large';
    case 429: return 'rate_limit_error';
    case 529: return 'overloaded_error';
  }
  return status >= 500 ? 'api_error' : 'invalid_request_error';
}

/** HTTP status for an Anthropic error type (used when a stream error must become a JSON response). */
export function statusForErrorType(type: AnthropicErrorType): number {
  switch (type) {
    case 'invalid_request_error': return 400;
    case 'authentication_error': return 401;
    case 'permission_error': return 403;
    case 'not_found_error': return 404;
    case 'request_too_large': return 413;
    case 'rate_limit_error': return 429;
    case 'overloaded_error': return 529;
  }
  return 502;
}

/** Best-effort Anthropic error type for an OpenAI error `code`/`type` reported inside a stream. */
export function errorTypeForCode(code: unknown): AnthropicErrorType {
  const text = String(code ?? '').toLowerCase();
  if (/rate_limit|rate-limit|quota|too_many/.test(text)) return 'rate_limit_error';
  if (/overload|capacity|unavailable/.test(text)) return 'overloaded_error';
  if (/auth|api_key|unauthori/.test(text)) return 'authentication_error';
  if (/permission|forbidden/.test(text)) return 'permission_error';
  if (/not_found|model_not_found/.test(text)) return 'not_found_error';
  if (/context_length|invalid|too_long|bad_request/.test(text)) return 'invalid_request_error';
  return 'api_error';
}

/** Pull a human-readable message out of an upstream (OpenAI-style or other) error body. */
export function upstreamErrorMessage(text: string, fallback: string): string {
  const trimmed = text.trim();
  if (!trimmed) return fallback;
  try {
    const parsed = JSON.parse(trimmed) as Record<string, unknown>;
    const err = parsed.error;
    if (typeof err === 'string') return err;
    if (err && typeof err === 'object' && typeof (err as {message?: unknown}).message === 'string') return (err as {message: string}).message;
    if (typeof parsed.message === 'string') return parsed.message;
    if (typeof parsed.detail === 'string') return parsed.detail;
  } catch { /* not JSON */ }
  return trimmed.length > 2000 ? trimmed.slice(0, 2000) + '…' : trimmed;
}

/**
 * Map an upstream HTTP failure to the status, Anthropic error body and headers the CLI expects.
 * The status code is preserved so the CLI's retry policy (429 / 5xx / 529) behaves as with Anthropic.
 */
export function mapError(status: number, message: string, upstreamHeaders?: Headers | Record<string, string | undefined>): MappedError {
  const headers: Record<string, string> = {};
  const retryAfter = upstreamHeaders instanceof Headers ? upstreamHeaders.get('retry-after') : upstreamHeaders?.['retry-after'];
  if (retryAfter) headers['retry-after'] = retryAfter;
  const safeStatus = Number.isInteger(status) && status >= 400 && status <= 599 ? status : 502;
  return {status: safeStatus, body: anthropicError(errorTypeForStatus(safeStatus), message || `Upstream returned HTTP ${status}`), headers};
}

/** Remove any occurrence of a secret from a string before it leaves the adapter. */
export function redact(text: string, secret: string): string {
  return secret && secret.length >= 4 ? text.split(secret).join('[redacted]') : text;
}
