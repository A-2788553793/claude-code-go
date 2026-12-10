import { randomBytes } from 'node:crypto';
import type { AnthropicErrorType } from './errors.js';
import type { AnthropicMessage, AnthropicStreamEvent, AnthropicUsage, StopReason, StreamContext } from './types.js';

export function newMessageId(): string { return 'msg_' + randomBytes(12).toString('hex'); }
export function newToolUseId(): string { return 'toolu_' + randomBytes(12).toString('hex'); }

interface Block {
  key: string;
  kind: 'text' | 'tool';
  id?: string;
  name?: string;
  /** Arguments received while the block was not yet open. */
  pending: string;
  /** Total argument text seen (used for the non-empty check and the late-arrival fallback). */
  seen: number;
  state: 'queued' | 'open' | 'closed';
  index?: number;
}

/**
 * Builds a well-formed Anthropic event sequence from protocol-agnostic calls.
 *
 * Anthropic streams one content block at a time, while OpenAI providers may announce several
 * tool calls before finishing the first. The builder keeps exactly one block open; tool calls
 * that start while another tool is open are queued (their argument fragments buffered) and are
 * emitted, in order, once the open block closes or the message finishes. Sequential upstreams
 * therefore stream live, and interleaving upstreams still produce correct, complete blocks.
 */
export class AnthropicStreamBuilder {
  private events: AnthropicStreamEvent[] = [];
  private blocks = new Map<string, Block>();
  private order: Block[] = [];
  private open: Block | undefined;
  private nextIndex = 0;
  private started = false;
  private done = false;
  readonly messageId: string;
  hasToolUse = false;

  constructor(private readonly ctx: StreamContext) {
    this.messageId = ctx.messageId ?? newMessageId();
  }

  /** Take the events produced since the last call. */
  drain(): AnthropicStreamEvent[] {
    const out = this.events;
    this.events = [];
    return out;
  }

  get finished(): boolean { return this.done; }

  start(): void {
    if (this.started) return;
    this.started = true;
    this.events.push({
      type: 'message_start',
      message: {
        id: this.messageId, type: 'message', role: 'assistant', model: this.ctx.model, content: [],
        stop_reason: null, stop_sequence: null,
        usage: {input_tokens: this.ctx.inputTokens ?? 0, output_tokens: 0},
      },
    });
  }

  text(key: string, text: string): void {
    if (!text || this.done) return;
    this.start();
    let block = this.blocks.get(key);
    if (block?.state === 'closed') block = undefined; // a fresh text segment after a closed one
    if (!block) {
      block = {key, kind: 'text', pending: '', seen: 0, state: 'queued'};
      this.blocks.set(key, block);
    }
    if (this.open !== block) {
      this.closeOpen();
      this.flushQueued();
      this.openBlock(block);
    }
    this.events.push({type: 'content_block_delta', index: block.index, delta: {type: 'text_delta', text}});
  }

  /** Register a tool call. Opens it immediately unless another tool call is currently open. */
  toolStart(key: string, id: string | undefined, name: string): void {
    if (this.done || this.blocks.has(key)) return;
    this.start();
    const block: Block = {key, kind: 'tool', id: id || newToolUseId(), name, pending: '', seen: 0, state: 'queued'};
    this.blocks.set(key, block);
    this.order.push(block);
    this.hasToolUse = true;
    if (this.open?.kind === 'tool') return; // queued behind the open tool call
    this.closeOpen();
    this.flushQueued(block);
    this.openBlock(block);
  }

  toolArgs(key: string, fragment: string): void {
    if (!fragment || this.done) return;
    const block = this.blocks.get(key);
    if (!block || block.kind !== 'tool') return;
    block.seen += fragment.length;
    if (block.state === 'open') this.events.push({type: 'content_block_delta', index: block.index, delta: {type: 'input_json_delta', partial_json: fragment}});
    else if (block.state === 'queued') block.pending += fragment;
    // Fragments for an already-closed block cannot be delivered; providers do not do this in practice.
  }

  /** Whether any argument text was seen for a tool call (used to backfill from `.done` events). */
  toolArgsSeen(key: string): boolean { return (this.blocks.get(key)?.seen ?? 0) > 0; }

  /** Close a specific block (e.g. Responses `output_item.done`). */
  close(key: string): void {
    const block = this.blocks.get(key);
    if (!block || block !== this.open) return;
    this.closeOpen();
    const next = this.order.find(b => b.state === 'queued');
    if (next) this.openBlock(next);
  }

  finish(stopReason: StopReason, usage?: Partial<AnthropicUsage>): void {
    if (this.done) return;
    this.start();
    this.closeOpen();
    this.flushQueued();
    const delta: Record<string, unknown> = {output_tokens: usage?.output_tokens ?? 0};
    if (usage?.input_tokens != null) delta.input_tokens = usage.input_tokens;
    if (usage?.cache_read_input_tokens != null) delta.cache_read_input_tokens = usage.cache_read_input_tokens;
    this.events.push({type: 'message_delta', delta: {stop_reason: stopReason, stop_sequence: null}, usage: delta});
    this.events.push({type: 'message_stop'});
    this.done = true;
  }

  /** Terminate the stream with an Anthropic `error` event (no message_stop follows). */
  error(type: AnthropicErrorType, message: string): void {
    if (this.done) return;
    this.events.push({type: 'error', error: {type, message}});
    this.done = true;
  }

  private openBlock(block: Block) {
    block.index = this.nextIndex++;
    block.state = 'open';
    this.open = block;
    const contentBlock = block.kind === 'text'
      ? {type: 'text', text: ''}
      : {type: 'tool_use', id: block.id, name: block.name, input: {}};
    this.events.push({type: 'content_block_start', index: block.index, content_block: contentBlock});
    if (block.pending) {
      this.events.push({type: 'content_block_delta', index: block.index, delta: {type: 'input_json_delta', partial_json: block.pending}});
      block.pending = '';
    }
  }

  private closeOpen() {
    const block = this.open;
    if (!block) return;
    this.events.push({type: 'content_block_stop', index: block.index});
    block.state = 'closed';
    this.open = undefined;
  }

  /** Emit every queued tool call (start + buffered args + stop), except `keep`. */
  private flushQueued(keep?: Block) {
    for (const block of this.order) {
      if (block.state !== 'queued' || block === keep) continue;
      this.openBlock(block);
      this.closeOpen();
    }
  }
}

/** Expand a complete Anthropic message into the equivalent stream events. */
export function messageToStreamEvents(message: AnthropicMessage): AnthropicStreamEvent[] {
  const builder = new AnthropicStreamBuilder({model: message.model, messageId: message.id, inputTokens: message.usage.input_tokens});
  builder.start();
  message.content.forEach((block, i) => {
    const key = String(i);
    if (block.type === 'text') builder.text(key, block.text);
    else { builder.toolStart(key, block.id, block.name); builder.toolArgs(key, JSON.stringify(block.input ?? {})); builder.close(key); }
  });
  builder.finish(message.stop_reason, message.usage);
  return builder.drain();
}

/** Parse tool-call arguments; invalid JSON is preserved as `{_raw}` rather than dropped. */
export function parseToolArguments(raw: unknown): unknown {
  if (raw && typeof raw === 'object') return raw;
  if (typeof raw !== 'string' || !raw.trim()) return {};
  try {
    const parsed: unknown = JSON.parse(raw);
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {_raw: raw};
  } catch {
    return {_raw: raw};
  }
}
