import type {
  AnthropicContentBlock, AnthropicDocumentBlock, AnthropicImageBlock, AnthropicRequest, AnthropicTool,
  AnthropicToolChoice, AnthropicToolResultBlock, AnthropicToolUseBlock, StopReason,
} from './types.js';

/** System prompt as a single string ('' when absent). */
export function systemText(system: AnthropicRequest['system']): string {
  if (!system) return '';
  if (typeof system === 'string') return system;
  return system.filter(b => b && b.type === 'text' && typeof b.text === 'string').map(b => b.text).join('\n\n');
}

export function blocksOf(content: string | AnthropicContentBlock[] | undefined): AnthropicContentBlock[] {
  if (content == null) return [];
  if (typeof content === 'string') return content ? [{type: 'text', text: content}] : [];
  return Array.isArray(content) ? content.filter(b => b && typeof b === 'object') : [];
}

export function isText(b: AnthropicContentBlock): b is {type: 'text'; text: string} { return b.type === 'text' && typeof (b as {text?: unknown}).text === 'string'; }
export function isImage(b: AnthropicContentBlock): b is AnthropicImageBlock { return b.type === 'image' && !!(b as {source?: unknown}).source; }
export function isDocument(b: AnthropicContentBlock): b is AnthropicDocumentBlock { return b.type === 'document' && !!(b as {source?: unknown}).source; }
export function isToolUse(b: AnthropicContentBlock): b is AnthropicToolUseBlock { return b.type === 'tool_use'; }
export function isToolResult(b: AnthropicContentBlock): b is AnthropicToolResultBlock { return b.type === 'tool_result'; }

/** Image source → URL usable by OpenAI (`data:` URL for base64, passthrough for url). */
export function imageUrl(block: AnthropicImageBlock): string | undefined {
  const source = block.source as {type?: string; media_type?: string; data?: string; url?: string};
  if (source.type === 'base64' && source.data) return `data:${source.media_type || 'image/png'};base64,${source.data}`;
  if (source.type === 'url' && source.url) return source.url;
  return undefined;
}

/** Plain-text rendition of a document block, or undefined when it must be sent as a file. */
export function documentText(block: AnthropicDocumentBlock): string | undefined {
  const source = block.source as {type?: string; data?: unknown; url?: string; content?: unknown};
  const title = block.title ? `${block.title}\n` : '';
  if (source.type === 'text' && typeof source.data === 'string') return title + source.data;
  if (source.type === 'url' && source.url) return `${title}[document: ${source.url}]`;
  if (source.type === 'content') return title + blocksOf(source.content as AnthropicContentBlock[]).filter(isText).map(b => b.text).join('\n');
  return undefined;
}

/** A base64 document (e.g. PDF) as a data URL. */
export function documentDataUrl(block: AnthropicDocumentBlock): string | undefined {
  const source = block.source as {type?: string; media_type?: string; data?: unknown};
  return source.type === 'base64' && typeof source.data === 'string' ? `data:${source.media_type || 'application/pdf'};base64,${source.data}` : undefined;
}

/**
 * Tool result → text (OpenAI tool outputs are strings). Images inside the result are returned
 * separately so the caller can attach them to a follow-up user message.
 */
export function flattenToolResult(block: AnthropicToolResultBlock): {text: string; images: AnthropicImageBlock[]} {
  const images: AnthropicImageBlock[] = [];
  const parts: string[] = [];
  for (const b of blocksOf(block.content)) {
    if (isText(b)) parts.push(b.text);
    else if (isImage(b)) { images.push(b); parts.push('[image attached below]'); }
    else if (isDocument(b)) parts.push(documentText(b) ?? '[document omitted]');
  }
  let text = parts.join('\n');
  if (block.is_error) text = text ? `[tool error] ${text}` : '[tool error]';
  return {text, images};
}

/** Client tools only: server tools (web_search_*, bash_*, …) have no input_schema and cannot be mapped. */
export function functionTools(tools: AnthropicTool[] | undefined): {name: string; description?: string; parameters: unknown}[] {
  if (!Array.isArray(tools)) return [];
  return tools
    .filter(t => t && typeof t.name === 'string' && t.input_schema && (t.type == null || t.type === 'custom'))
    .map(t => ({name: t.name, ...(t.description ? {description: t.description} : {}), parameters: t.input_schema}));
}

export type MappedToolChoice = 'auto' | 'required' | 'none' | {name: string} | undefined;

export function mapToolChoice(choice: AnthropicToolChoice | undefined): MappedToolChoice {
  switch (choice?.type) {
    case 'auto': return 'auto';
    case 'any': return 'required';
    case 'none': return 'none';
    case 'tool': return {name: choice.name};
  }
  return undefined;
}

export function parallelDisabled(choice: AnthropicToolChoice | undefined): boolean {
  return !!choice && 'disable_parallel_tool_use' in choice && choice.disable_parallel_tool_use === true;
}

export function finiteNumber(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined;
}

/** Chat Completions finish_reason → Anthropic stop_reason. */
export function mapFinishReason(reason: string | null | undefined, hasToolUse: boolean): StopReason {
  if (reason === 'length') return 'max_tokens';
  if (reason === 'tool_calls' || reason === 'function_call' || hasToolUse) return 'tool_use';
  return 'end_turn'; // stop, content_filter, null
}
