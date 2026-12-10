// Anthropic Messages <-> OpenAI Chat Completions.
import { AnthropicStreamBuilder, newMessageId, newToolUseId, parseToolArguments } from './builder.js';
import {
  blocksOf, documentDataUrl, documentText, finiteNumber, flattenToolResult, functionTools, imageUrl,
  isDocument, isImage, isText, isToolResult, isToolUse, mapFinishReason, mapToolChoice, parallelDisabled, systemText,
} from './common.js';
import { errorTypeForCode } from './errors.js';
import type {
  AnthropicContentBlock, AnthropicImageBlock, AnthropicMessage, AnthropicRequest, AnthropicResponseBlock,
  AnthropicStreamEvent, AnthropicUsage, SseEvent, StreamContext,
} from './types.js';

type ChatPart =
  | {type: 'text'; text: string}
  | {type: 'image_url'; image_url: {url: string}}
  | {type: 'file'; file: {filename?: string; file_data: string}};
type ChatToolCall = {id: string; type: 'function'; function: {name: string; arguments: string}};
export type ChatMessage =
  | {role: 'system'; content: string}
  | {role: 'user'; content: string | ChatPart[]}
  | {role: 'assistant'; content: string | null; tool_calls?: ChatToolCall[]}
  | {role: 'tool'; tool_call_id: string; content: string};

export interface ChatRequest {
  model: string;
  messages: ChatMessage[];
  max_completion_tokens?: number;
  temperature?: number;
  top_p?: number;
  stop?: string[];
  tools?: {type: 'function'; function: {name: string; description?: string; parameters: unknown}}[];
  tool_choice?: 'auto' | 'required' | 'none' | {type: 'function'; function: {name: string}};
  parallel_tool_calls?: boolean;
  stream?: boolean;
  stream_options?: {include_usage: boolean};
}

function userParts(blocks: AnthropicContentBlock[]): ChatPart[] {
  const parts: ChatPart[] = [];
  for (const b of blocks) {
    if (isText(b)) { if (b.text) parts.push({type: 'text', text: b.text}); }
    else if (isImage(b)) { const url = imageUrl(b); if (url) parts.push({type: 'image_url', image_url: {url}}); }
    else if (isDocument(b)) {
      const text = documentText(b);
      const data = text === undefined ? documentDataUrl(b) : undefined;
      if (text !== undefined) parts.push({type: 'text', text});
      else if (data) parts.push({type: 'file', file: {...(b.title ? {filename: b.title} : {}), file_data: data}});
    }
    // thinking, redacted_thinking, server tool blocks etc. are dropped
  }
  return parts;
}

/** Collapse all-text part lists to a plain string for maximum provider compatibility. */
function compactUser(parts: ChatPart[]): string | ChatPart[] {
  return parts.every(p => p.type === 'text') ? parts.map(p => (p as {text: string}).text).join('\n\n') : parts;
}

export function toChatMessages(req: AnthropicRequest): ChatMessage[] {
  const out: ChatMessage[] = [];
  const system = systemText(req.system);
  if (system) out.push({role: 'system', content: system});
  for (const message of Array.isArray(req.messages) ? req.messages : []) {
    const blocks = blocksOf(message.content);
    if (message.role === 'assistant') {
      const text = blocks.filter(isText).map(b => b.text).join('');
      const toolCalls: ChatToolCall[] = blocks.filter(isToolUse).map(b => ({
        id: b.id, type: 'function', function: {name: b.name, arguments: JSON.stringify(b.input ?? {})},
      }));
      if (!text && !toolCalls.length) continue; // e.g. thinking-only turns
      out.push({role: 'assistant', content: text || null, ...(toolCalls.length ? {tool_calls: toolCalls} : {})});
      continue;
    }
    // User turn: tool results must directly follow the assistant tool_calls, so emit them first.
    const toolImages: AnthropicImageBlock[] = [];
    for (const b of blocks.filter(isToolResult)) {
      const {text, images} = flattenToolResult(b);
      out.push({role: 'tool', tool_call_id: b.tool_use_id, content: text});
      toolImages.push(...images);
    }
    const parts = [...userParts(toolImages), ...userParts(blocks.filter(b => !isToolResult(b)))];
    if (parts.length) out.push({role: 'user', content: compactUser(parts)});
  }
  return out;
}

export function toChatRequest(req: AnthropicRequest): ChatRequest {
  const out: ChatRequest = {model: req.model, messages: toChatMessages(req)};
  const maxTokens = finiteNumber(req.max_tokens);
  if (maxTokens !== undefined) out.max_completion_tokens = maxTokens;
  const temperature = finiteNumber(req.temperature);
  if (temperature !== undefined) out.temperature = temperature;
  const topP = finiteNumber(req.top_p);
  if (topP !== undefined) out.top_p = topP;
  if (Array.isArray(req.stop_sequences) && req.stop_sequences.length) out.stop = req.stop_sequences;
  const tools = functionTools(req.tools);
  const choice = mapToolChoice(req.tool_choice);
  if (tools.length) {
    out.tools = tools.map(t => ({type: 'function', function: t}));
    if (choice) out.tool_choice = typeof choice === 'string' ? choice : {type: 'function', function: {name: choice.name}};
    if (parallelDisabled(req.tool_choice)) out.parallel_tool_calls = false;
  }
  if (req.stream) { out.stream = true; out.stream_options = {include_usage: true}; }
  return out;
}

interface ChatUsage { prompt_tokens?: number; completion_tokens?: number; prompt_tokens_details?: {cached_tokens?: number} }

/** OpenAI counts cached prompt tokens inside prompt_tokens; Anthropic reports them separately. */
export function chatUsage(usage: ChatUsage | null | undefined): AnthropicUsage | undefined {
  if (!usage) return undefined;
  const prompt = finiteNumber(usage.prompt_tokens) ?? 0;
  const cached = finiteNumber(usage.prompt_tokens_details?.cached_tokens) ?? 0;
  return {
    input_tokens: Math.max(0, prompt - cached),
    output_tokens: finiteNumber(usage.completion_tokens) ?? 0,
    ...(cached ? {cache_read_input_tokens: cached} : {}),
  };
}

interface ChatCompletion {
  id?: string;
  choices?: {message?: {content?: string | null; refusal?: string | null; tool_calls?: {id?: string; function?: {name?: string; arguments?: string}}[]}; finish_reason?: string | null}[];
  usage?: ChatUsage;
}

export function chatResponseToAnthropic(body: unknown, model: string): AnthropicMessage {
  const completion = (body ?? {}) as ChatCompletion;
  const choice = completion.choices?.[0];
  const content: AnthropicResponseBlock[] = [];
  const text = choice?.message?.content || choice?.message?.refusal;
  if (text) content.push({type: 'text', text});
  for (const call of choice?.message?.tool_calls ?? []) {
    content.push({type: 'tool_use', id: call.id || newToolUseId(), name: call.function?.name ?? '', input: parseToolArguments(call.function?.arguments)});
  }
  const hasToolUse = content.some(b => b.type === 'tool_use');
  return {
    id: newMessageId(), type: 'message', role: 'assistant', model, content,
    stop_reason: mapFinishReason(choice?.finish_reason, hasToolUse), stop_sequence: null,
    usage: chatUsage(completion.usage) ?? {input_tokens: 0, output_tokens: 0},
  };
}

interface ChatChunk {
  choices?: {
    delta?: {
      content?: string | null;
      refusal?: string | null;
      tool_calls?: {index?: number; id?: string; function?: {name?: string; arguments?: string}}[];
    };
    finish_reason?: string | null;
  }[];
  usage?: ChatUsage | null;
  error?: {message?: string; type?: string; code?: string};
}

/** Convert an OpenAI Chat Completions SSE stream into Anthropic stream events. */
export async function* chatStreamToAnthropic(events: AsyncIterable<SseEvent>, ctx: StreamContext): AsyncGenerator<AnthropicStreamEvent> {
  const builder = new AnthropicStreamBuilder(ctx);
  // Per tool-call index: metadata may arrive across several fragments before the name is known.
  const calls = new Map<number, {id?: string; name?: string; buffered: string; started: boolean}>();
  let finishReason: string | null | undefined;
  let usage: AnthropicUsage | undefined;
  let sawDone = false;
  builder.start();
  yield* builder.drain();
  try {
    for await (const event of events) {
      if (event.data === '[DONE]') { sawDone = true; break; }
      let chunk: ChatChunk;
      try { chunk = JSON.parse(event.data) as ChatChunk; } catch { continue; }
      if (chunk.error) {
        builder.error(errorTypeForCode(chunk.error.type ?? chunk.error.code), chunk.error.message || 'Upstream stream error');
        yield* builder.drain();
        return;
      }
      if (chunk.usage) usage = chatUsage(chunk.usage);
      const choice = chunk.choices?.[0];
      if (!choice) continue;
      const delta = choice.delta ?? {};
      // reasoning / reasoning_content deltas are intentionally dropped
      if (delta.content) builder.text('text', delta.content);
      if (delta.refusal) builder.text('text', delta.refusal);
      (delta.tool_calls ?? []).forEach((tc, position) => {
        const index = typeof tc.index === 'number' ? tc.index : position;
        let call = calls.get(index);
        if (!call) { call = {buffered: '', started: false}; calls.set(index, call); }
        if (tc.id && !call.id) call.id = tc.id;
        if (tc.function?.name && !call.name) call.name = tc.function.name;
        const fragment = tc.function?.arguments ?? '';
        const key = 'tool:' + index;
        if (!call.started && call.name) {
          call.started = true;
          builder.toolStart(key, call.id, call.name);
          builder.toolArgs(key, call.buffered);
          call.buffered = '';
        }
        if (call.started) builder.toolArgs(key, fragment);
        else call.buffered += fragment;
      });
      if (choice.finish_reason) finishReason = choice.finish_reason;
      yield* builder.drain();
    }
  } catch (error) {
    builder.error('api_error', `Upstream stream interrupted: ${error instanceof Error ? error.message : String(error)}`);
    yield* builder.drain();
    return;
  }
  if (!sawDone && !finishReason) {
    builder.error('api_error', 'Upstream stream ended before the response completed');
    yield* builder.drain();
    return;
  }
  // Calls whose name never arrived still need a block so the conversation stays consistent.
  for (const [index, call] of calls) {
    if (call.started) continue;
    builder.toolStart('tool:' + index, call.id, call.name ?? '');
    builder.toolArgs('tool:' + index, call.buffered);
  }
  builder.finish(mapFinishReason(finishReason, builder.hasToolUse), usage);
  yield* builder.drain();
}
