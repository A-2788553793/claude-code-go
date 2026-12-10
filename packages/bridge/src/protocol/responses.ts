// Anthropic Messages <-> OpenAI Responses.
import { AnthropicStreamBuilder, newMessageId, newToolUseId, parseToolArguments } from './builder.js';
import {
  blocksOf, documentDataUrl, documentText, finiteNumber, flattenToolResult, functionTools, imageUrl,
  isDocument, isImage, isText, isToolResult, isToolUse, mapToolChoice, parallelDisabled, systemText,
} from './common.js';
import { errorTypeForCode } from './errors.js';
import type {
  AnthropicContentBlock, AnthropicImageBlock, AnthropicMessage, AnthropicRequest, AnthropicResponseBlock,
  AnthropicStreamEvent, AnthropicUsage, SseEvent, StopReason, StreamContext,
} from './types.js';

type InputPart =
  | {type: 'input_text'; text: string}
  | {type: 'input_image'; image_url: string; detail: 'auto'}
  | {type: 'input_file'; filename: string; file_data: string};
export type ResponsesInputItem =
  | {type: 'message'; role: 'user'; content: InputPart[]}
  | {type: 'message'; role: 'assistant'; content: string}
  | {type: 'function_call'; call_id: string; name: string; arguments: string}
  | {type: 'function_call_output'; call_id: string; output: string};

export interface ResponsesRequest {
  model: string;
  input: ResponsesInputItem[];
  instructions?: string;
  max_output_tokens?: number;
  temperature?: number;
  top_p?: number;
  tools?: {type: 'function'; name: string; description?: string; parameters: unknown; strict: false}[];
  tool_choice?: 'auto' | 'required' | 'none' | {type: 'function'; name: string};
  parallel_tool_calls?: boolean;
  stream?: boolean;
  store: false;
}

/** OpenAI rejects max_output_tokens below 16. */
const MIN_OUTPUT_TOKENS = 16;

function inputParts(blocks: AnthropicContentBlock[]): InputPart[] {
  const parts: InputPart[] = [];
  for (const b of blocks) {
    if (isText(b)) { if (b.text) parts.push({type: 'input_text', text: b.text}); }
    else if (isImage(b)) { const url = imageUrl(b); if (url) parts.push({type: 'input_image', image_url: url, detail: 'auto'}); }
    else if (isDocument(b)) {
      const text = documentText(b);
      const data = text === undefined ? documentDataUrl(b) : undefined;
      if (text !== undefined) parts.push({type: 'input_text', text});
      else if (data) parts.push({type: 'input_file', filename: b.title || 'document.pdf', file_data: data});
    }
  }
  return parts;
}

export function toResponsesInput(req: AnthropicRequest): ResponsesInputItem[] {
  const out: ResponsesInputItem[] = [];
  for (const message of Array.isArray(req.messages) ? req.messages : []) {
    const blocks = blocksOf(message.content);
    if (message.role === 'assistant') {
      // Preserve block order: text segments become assistant messages, tool_use becomes function_call.
      let text = '';
      const flush = () => { if (text) out.push({type: 'message', role: 'assistant', content: text}); text = ''; };
      for (const b of blocks) {
        if (isText(b)) text += b.text;
        else if (isToolUse(b)) { flush(); out.push({type: 'function_call', call_id: b.id, name: b.name, arguments: JSON.stringify(b.input ?? {})}); }
      }
      flush();
      continue;
    }
    const toolImages: AnthropicImageBlock[] = [];
    for (const b of blocks.filter(isToolResult)) {
      const {text, images} = flattenToolResult(b);
      out.push({type: 'function_call_output', call_id: b.tool_use_id, output: text});
      toolImages.push(...images);
    }
    const parts = [...inputParts(toolImages), ...inputParts(blocks.filter(b => !isToolResult(b)))];
    if (parts.length) out.push({type: 'message', role: 'user', content: parts});
  }
  return out;
}

export function toResponsesRequest(req: AnthropicRequest): ResponsesRequest {
  const out: ResponsesRequest = {model: req.model, input: toResponsesInput(req), store: false};
  const instructions = systemText(req.system);
  if (instructions) out.instructions = instructions;
  const maxTokens = finiteNumber(req.max_tokens);
  if (maxTokens !== undefined) out.max_output_tokens = Math.max(MIN_OUTPUT_TOKENS, maxTokens);
  const temperature = finiteNumber(req.temperature);
  if (temperature !== undefined) out.temperature = temperature;
  const topP = finiteNumber(req.top_p);
  if (topP !== undefined) out.top_p = topP;
  // stop_sequences, top_k, thinking and metadata have no Responses equivalent and are dropped.
  const tools = functionTools(req.tools);
  const choice = mapToolChoice(req.tool_choice);
  if (tools.length) {
    out.tools = tools.map(t => ({type: 'function', ...t, strict: false}));
    if (choice) out.tool_choice = typeof choice === 'string' ? choice : {type: 'function', name: choice.name};
    if (parallelDisabled(req.tool_choice)) out.parallel_tool_calls = false;
  }
  if (req.stream) out.stream = true;
  return out;
}

interface ResponsesUsage { input_tokens?: number; output_tokens?: number; input_tokens_details?: {cached_tokens?: number} }
interface ResponsesOutputItem {
  type?: string;
  id?: string;
  call_id?: string;
  name?: string;
  arguments?: string;
  content?: {type?: string; text?: string; refusal?: string}[];
}
interface ResponsesObject {
  id?: string;
  status?: string;
  output?: ResponsesOutputItem[];
  usage?: ResponsesUsage | null;
  incomplete_details?: {reason?: string} | null;
  error?: {code?: string; message?: string} | null;
}

export function responsesUsage(usage: ResponsesUsage | null | undefined): AnthropicUsage | undefined {
  if (!usage) return undefined;
  const input = finiteNumber(usage.input_tokens) ?? 0;
  const cached = finiteNumber(usage.input_tokens_details?.cached_tokens) ?? 0;
  return {
    input_tokens: Math.max(0, input - cached),
    output_tokens: finiteNumber(usage.output_tokens) ?? 0,
    ...(cached ? {cache_read_input_tokens: cached} : {}),
  };
}

export function responsesStopReason(response: ResponsesObject | undefined, hasToolUse: boolean): StopReason {
  if (response?.status === 'incomplete' && response.incomplete_details?.reason === 'max_output_tokens') return 'max_tokens';
  if (hasToolUse) return 'tool_use';
  return 'end_turn';
}

function messageText(item: ResponsesOutputItem): string {
  return (item.content ?? []).map(c => c.type === 'refusal' ? c.refusal ?? '' : c.text ?? '').join('');
}

export function responsesResponseToAnthropic(body: unknown, model: string): AnthropicMessage {
  const response = (body ?? {}) as ResponsesObject;
  const content: AnthropicResponseBlock[] = [];
  for (const item of response.output ?? []) {
    if (item.type === 'message') { const text = messageText(item); if (text) content.push({type: 'text', text}); }
    else if (item.type === 'function_call') content.push({type: 'tool_use', id: item.call_id || item.id || newToolUseId(), name: item.name ?? '', input: parseToolArguments(item.arguments)});
    // reasoning items are dropped
  }
  return {
    id: newMessageId(), type: 'message', role: 'assistant', model, content,
    stop_reason: responsesStopReason(response, content.some(b => b.type === 'tool_use')), stop_sequence: null,
    usage: responsesUsage(response.usage) ?? {input_tokens: 0, output_tokens: 0},
  };
}

interface ResponsesStreamEvent {
  type?: string;
  output_index?: number;
  item_id?: string;
  item?: ResponsesOutputItem;
  delta?: string;
  arguments?: string;
  response?: ResponsesObject;
  code?: string;
  message?: string;
  error?: {code?: string; type?: string; message?: string};
}

/** Convert an OpenAI Responses SSE stream into Anthropic stream events. */
export async function* responsesStreamToAnthropic(events: AsyncIterable<SseEvent>, ctx: StreamContext): AsyncGenerator<AnthropicStreamEvent> {
  const builder = new AnthropicStreamBuilder(ctx);
  const textSeen = new Set<number>();
  const keyOf = (e: ResponsesStreamEvent) => String(e.output_index ?? e.item_id ?? 0);
  builder.start();
  yield* builder.drain();
  try {
    for await (const sse of events) {
      if (sse.data === '[DONE]') break;
      let e: ResponsesStreamEvent;
      try { e = JSON.parse(sse.data) as ResponsesStreamEvent; } catch { continue; }
      const type = e.type ?? sse.event;
      const key = keyOf(e);
      switch (type) {
        case 'response.output_item.added':
          if (e.item?.type === 'function_call') {
            builder.toolStart('tool:' + key, e.item.call_id || e.item.id, e.item.name ?? '');
            if (e.item.arguments) builder.toolArgs('tool:' + key, e.item.arguments);
          }
          break;
        case 'response.output_text.delta':
        case 'response.refusal.delta':
          if (e.delta) { textSeen.add(e.output_index ?? 0); builder.text('text:' + key, e.delta); }
          break;
        case 'response.function_call_arguments.delta':
          builder.toolArgs('tool:' + key, e.delta ?? '');
          break;
        case 'response.function_call_arguments.done':
          if (!builder.toolArgsSeen('tool:' + key)) builder.toolArgs('tool:' + key, e.arguments ?? '');
          break;
        case 'response.output_item.done':
          if (e.item?.type === 'function_call') {
            builder.toolStart('tool:' + key, e.item.call_id || e.item.id, e.item.name ?? ''); // no-op if already started
            if (!builder.toolArgsSeen('tool:' + key)) builder.toolArgs('tool:' + key, e.item.arguments ?? '');
            builder.close('tool:' + key);
          } else if (e.item?.type === 'message') {
            if (!textSeen.has(e.output_index ?? 0)) builder.text('text:' + key, messageText(e.item));
            builder.close('text:' + key);
          }
          break;
        case 'response.completed':
        case 'response.incomplete':
          builder.finish(responsesStopReason(e.response, builder.hasToolUse), responsesUsage(e.response?.usage));
          break;
        case 'response.failed': {
          const err = e.response?.error;
          builder.error(errorTypeForCode(err?.code), err?.message || 'Upstream response failed');
          break;
        }
        case 'error':
          builder.error(errorTypeForCode(e.code ?? e.error?.code ?? e.error?.type), e.message ?? e.error?.message ?? 'Upstream stream error');
          break;
        // response.created, response.in_progress, content_part.*, reasoning_* … carry nothing we need.
      }
      yield* builder.drain();
      if (builder.finished) return;
    }
  } catch (error) {
    builder.error('api_error', `Upstream stream interrupted: ${error instanceof Error ? error.message : String(error)}`);
    yield* builder.drain();
    return;
  }
  builder.error('api_error', 'Upstream stream ended before the response completed');
  yield* builder.drain();
}
