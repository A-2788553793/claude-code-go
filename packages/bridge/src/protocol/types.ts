// Loose shapes for the subset of the Anthropic Messages API the adapter understands.
// Unknown fields are tolerated everywhere; the translators only read what they need.

export type UpstreamProtocol = 'anthropic' | 'openai-chat' | 'openai-responses';

export interface AnthropicTextBlock { type: 'text'; text: string }
export interface AnthropicImageBlock {
  type: 'image';
  source: {type: 'base64'; media_type: string; data: string} | {type: 'url'; url: string};
}
export interface AnthropicDocumentBlock {
  type: 'document';
  source: {type: 'base64'; media_type: string; data: string} | {type: 'text'; media_type?: string; data: string} | {type: 'url'; url: string} | {type: string; [k: string]: unknown};
  title?: string;
}
export interface AnthropicToolUseBlock { type: 'tool_use'; id: string; name: string; input: unknown }
export interface AnthropicToolResultBlock {
  type: 'tool_result';
  tool_use_id: string;
  content?: string | AnthropicContentBlock[];
  is_error?: boolean;
}
export interface AnthropicThinkingBlock { type: 'thinking' | 'redacted_thinking'; [k: string]: unknown }
export type AnthropicContentBlock =
  | AnthropicTextBlock | AnthropicImageBlock | AnthropicDocumentBlock
  | AnthropicToolUseBlock | AnthropicToolResultBlock | AnthropicThinkingBlock
  | {type: string; [k: string]: unknown};

export interface AnthropicMessageParam { role: 'user' | 'assistant'; content: string | AnthropicContentBlock[] }

export interface AnthropicTool { name: string; description?: string; input_schema?: unknown; type?: string }
export type AnthropicToolChoice =
  | {type: 'auto'; disable_parallel_tool_use?: boolean}
  | {type: 'any'; disable_parallel_tool_use?: boolean}
  | {type: 'tool'; name: string; disable_parallel_tool_use?: boolean}
  | {type: 'none'};

export interface AnthropicRequest {
  model: string;
  messages: AnthropicMessageParam[];
  system?: string | AnthropicTextBlock[];
  max_tokens?: number;
  temperature?: number;
  top_p?: number;
  top_k?: number;
  stop_sequences?: string[];
  stream?: boolean;
  tools?: AnthropicTool[];
  tool_choice?: AnthropicToolChoice;
  [k: string]: unknown;
}

export type StopReason = 'end_turn' | 'max_tokens' | 'tool_use' | 'stop_sequence' | 'refusal';

export interface AnthropicUsage {
  input_tokens: number;
  output_tokens: number;
  cache_read_input_tokens?: number;
}

export type AnthropicResponseBlock =
  | {type: 'text'; text: string}
  | {type: 'tool_use'; id: string; name: string; input: unknown};

export interface AnthropicMessage {
  id: string;
  type: 'message';
  role: 'assistant';
  model: string;
  content: AnthropicResponseBlock[];
  stop_reason: StopReason;
  stop_sequence: null;
  usage: AnthropicUsage;
}

/** One Anthropic SSE event (the `type` field doubles as the SSE `event:` name). */
export type AnthropicStreamEvent = {type: string; [k: string]: unknown};

export interface StreamContext {
  /** Model name echoed back to the client (the requested model). */
  model: string;
  /** Message id; generated when omitted. */
  messageId?: string;
  /** Input-token estimate placed in message_start until real usage arrives. */
  inputTokens?: number;
}

/** A parsed upstream SSE event. */
export interface SseEvent { event?: string; data: string }
