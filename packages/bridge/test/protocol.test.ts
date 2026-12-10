import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { request } from 'node:http';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  startProtocolAdapter, toChatRequest, toResponsesRequest, chatStreamToAnthropic, responsesStreamToAnthropic,
  chatResponseToAnthropic, responsesResponseToAnthropic, mapError, estimateTokens, parseSseText, SseParser,
  streamToMessage, messageToStreamEvents, mapFinishReason, normalizeBaseUrl,
  type AnthropicRequest, type AnthropicStreamEvent, type AnthropicMessage, type SseEvent,
} from '../src/protocol/index.js';

const fixtureDir = join(fileURLToPath(new URL('.', import.meta.url)), 'fixtures', 'protocol');
const fixture = (name: string) => readFileSync(join(fixtureDir, name), 'utf8');
const CREDENTIAL = 'sk-upstream-secret-credential-123456';

async function* sseFrom(text: string): AsyncGenerator<SseEvent> { yield* parseSseText(text); }
async function collect<T>(it: AsyncIterable<T>): Promise<T[]> { const out: T[] = []; for await (const v of it) out.push(v); return out; }
async function* replay<T>(items: T[]): AsyncGenerator<T> { yield* items; }

/** Validates Anthropic stream invariants: message_start first, sequential non-overlapping blocks, proper termination. */
function checkSequence(events: AnthropicStreamEvent[]): void {
  assert.equal(events[0]?.type, 'message_start');
  let open: number | undefined;
  let next = 0;
  for (const e of events.slice(1)) {
    if (e.type === 'content_block_start') { assert.equal(open, undefined, 'only one block open at a time'); assert.equal(e.index, next++); open = e.index as number; }
    else if (e.type === 'content_block_delta') assert.equal(e.index, open);
    else if (e.type === 'content_block_stop') { assert.equal(e.index, open); open = undefined; }
    else if (e.type === 'message_delta') assert.equal(open, undefined, 'message_delta with an open block');
    // An Anthropic `error` event may arrive mid-block; the stream simply ends there.
  }
  const last = events.at(-1)!;
  if (last.type !== 'error') { assert.equal(last.type, 'message_stop'); assert.equal(events.at(-2)?.type, 'message_delta'); }
}

async function fold(events: AnthropicStreamEvent[]): Promise<AnthropicMessage> {
  const result = await streamToMessage(replay(events), 'm');
  assert.equal(result.type, 'message');
  return result as AnthropicMessage;
}

/** Turn a string into a byte stream delivered in small chunks (exercises the SSE parser). */
function byteStream(text: string, size = 7): ReadableStream<Uint8Array> {
  const bytes = new TextEncoder().encode(text);
  let offset = 0;
  return new ReadableStream({
    pull(controller) {
      if (offset >= bytes.length) { controller.close(); return; }
      controller.enqueue(bytes.slice(offset, offset + size));
      offset += size;
    },
  });
}

const sampleRequest: AnthropicRequest = {
  model: 'gpt-4.1',
  max_tokens: 1024,
  temperature: 0.2,
  top_p: 0.9,
  top_k: 5,
  stop_sequences: ['END'],
  system: [{type: 'text', text: 'You are helpful.'}, {type: 'text', text: 'Be brief.'}],
  tools: [
    {name: 'Read', description: 'Read a file', input_schema: {type: 'object', properties: {file_path: {type: 'string'}}}},
    {name: 'web_search', type: 'web_search_20250305'},
  ],
  tool_choice: {type: 'auto', disable_parallel_tool_use: true},
  thinking: {type: 'enabled', budget_tokens: 2000},
  messages: [
    {role: 'user', content: [
      {type: 'text', text: 'Look at this'},
      {type: 'image', source: {type: 'base64', media_type: 'image/jpeg', data: 'AAAA'}},
      {type: 'image', source: {type: 'url', url: 'https://example.test/cat.png'}},
    ]},
    {role: 'assistant', content: [
      {type: 'thinking', thinking: 'hmm', signature: 'sig'},
      {type: 'redacted_thinking', data: 'xxx'},
      {type: 'text', text: 'Reading.'},
      {type: 'tool_use', id: 'toolu_1', name: 'Read', input: {file_path: '/a'}},
      {type: 'tool_use', id: 'toolu_2', name: 'Read', input: {file_path: '/b'}},
    ]},
    {role: 'user', content: [
      {type: 'tool_result', tool_use_id: 'toolu_1', content: 'contents of a'},
      {type: 'tool_result', tool_use_id: 'toolu_2', is_error: true, content: [
        {type: 'text', text: 'not found'},
        {type: 'image', source: {type: 'base64', media_type: 'image/png', data: 'BBBB'}},
      ]},
      {type: 'text', text: 'Continue'},
    ]},
  ],
};

// ---------------------------------------------------------------- request translation

test('toChatRequest maps system, multimodal, tools, tool calls and results', () => {
  const out = toChatRequest({...sampleRequest, stream: true});
  assert.equal(out.model, 'gpt-4.1');
  assert.equal(out.max_completion_tokens, 1024);
  assert.equal(out.temperature, 0.2);
  assert.equal(out.top_p, 0.9);
  assert.deepEqual(out.stop, ['END']);
  assert.equal(out.stream, true);
  assert.deepEqual(out.stream_options, {include_usage: true});
  assert.equal(out.tool_choice, 'auto');
  assert.equal(out.parallel_tool_calls, false);
  assert.deepEqual(out.tools, [{type: 'function', function: {name: 'Read', description: 'Read a file', parameters: {type: 'object', properties: {file_path: {type: 'string'}}}}}]);
  assert.ok(!('top_k' in out) && !('thinking' in out) && !('max_tokens' in out));
  assert.deepEqual(out.messages, [
    {role: 'system', content: 'You are helpful.\n\nBe brief.'},
    {role: 'user', content: [
      {type: 'text', text: 'Look at this'},
      {type: 'image_url', image_url: {url: 'data:image/jpeg;base64,AAAA'}},
      {type: 'image_url', image_url: {url: 'https://example.test/cat.png'}},
    ]},
    {role: 'assistant', content: 'Reading.', tool_calls: [
      {id: 'toolu_1', type: 'function', function: {name: 'Read', arguments: '{"file_path":"/a"}'}},
      {id: 'toolu_2', type: 'function', function: {name: 'Read', arguments: '{"file_path":"/b"}'}},
    ]},
    {role: 'tool', tool_call_id: 'toolu_1', content: 'contents of a'},
    {role: 'tool', tool_call_id: 'toolu_2', content: '[tool error] not found\n[image attached below]'},
    {role: 'user', content: [
      {type: 'image_url', image_url: {url: 'data:image/png;base64,BBBB'}},
      {type: 'text', text: 'Continue'},
    ]},
  ]);
});

test('toChatRequest: string content, thinking-only turn, no tools, no stream', () => {
  const out = toChatRequest({model: 'm', system: 'sys', messages: [
    {role: 'user', content: 'hi'},
    {role: 'assistant', content: [{type: 'thinking', thinking: 'x'}]},
    {role: 'user', content: [{type: 'text', text: 'a'}, {type: 'text', text: 'b'}]},
  ], tool_choice: {type: 'any'}});
  assert.deepEqual(out.messages, [{role: 'system', content: 'sys'}, {role: 'user', content: 'hi'}, {role: 'user', content: 'a\n\nb'}]);
  assert.ok(!('tools' in out) && !('tool_choice' in out) && !('stream' in out) && !('stream_options' in out));
});

test('toResponsesRequest maps instructions, input items, tools and strips unsupported fields', () => {
  const out = toResponsesRequest({...sampleRequest, stream: true});
  assert.equal(out.store, false);
  assert.equal(out.stream, true);
  assert.equal(out.instructions, 'You are helpful.\n\nBe brief.');
  assert.equal(out.max_output_tokens, 1024);
  assert.equal(out.temperature, 0.2);
  assert.equal(out.top_p, 0.9);
  assert.equal(out.tool_choice, 'auto');
  assert.equal(out.parallel_tool_calls, false);
  for (const key of ['stop', 'stop_sequences', 'top_k', 'thinking', 'stream_options', 'messages', 'system']) assert.ok(!(key in out), key);
  assert.deepEqual(out.tools, [{type: 'function', name: 'Read', description: 'Read a file', parameters: {type: 'object', properties: {file_path: {type: 'string'}}}, strict: false}]);
  assert.deepEqual(out.input, [
    {type: 'message', role: 'user', content: [
      {type: 'input_text', text: 'Look at this'},
      {type: 'input_image', image_url: 'data:image/jpeg;base64,AAAA', detail: 'auto'},
      {type: 'input_image', image_url: 'https://example.test/cat.png', detail: 'auto'},
    ]},
    {type: 'message', role: 'assistant', content: 'Reading.'},
    {type: 'function_call', call_id: 'toolu_1', name: 'Read', arguments: '{"file_path":"/a"}'},
    {type: 'function_call', call_id: 'toolu_2', name: 'Read', arguments: '{"file_path":"/b"}'},
    {type: 'function_call_output', call_id: 'toolu_1', output: 'contents of a'},
    {type: 'function_call_output', call_id: 'toolu_2', output: '[tool error] not found\n[image attached below]'},
    {type: 'message', role: 'user', content: [
      {type: 'input_image', image_url: 'data:image/png;base64,BBBB', detail: 'auto'},
      {type: 'input_text', text: 'Continue'},
    ]},
  ]);
});

test('tool_choice mapping for both protocols', () => {
  const base = {model: 'm', messages: [], tools: [{name: 't', input_schema: {type: 'object'}}]};
  const cases: [AnthropicRequest['tool_choice'], unknown, unknown][] = [
    [{type: 'auto'}, 'auto', 'auto'],
    [{type: 'any'}, 'required', 'required'],
    [{type: 'none'}, 'none', 'none'],
    [{type: 'tool', name: 't'}, {type: 'function', function: {name: 't'}}, {type: 'function', name: 't'}],
    [undefined, undefined, undefined],
  ];
  for (const [choice, chat, responses] of cases) {
    assert.deepEqual(toChatRequest({...base, tool_choice: choice}).tool_choice, chat);
    assert.deepEqual(toResponsesRequest({...base, tool_choice: choice}).tool_choice, responses);
  }
  assert.equal(toResponsesRequest({...base, max_tokens: 1}).max_output_tokens, 16);
});

// ---------------------------------------------------------------- Chat streaming

test('chat stream: plain text (reasoning dropped, usage with cache)', async () => {
  const events = await collect(chatStreamToAnthropic(sseFrom(fixture('chat-text.sse')), {model: 'claude-x', inputTokens: 7}));
  checkSequence(events);
  assert.deepEqual(events.map(e => e.type), ['message_start', 'content_block_start', 'content_block_delta', 'content_block_delta', 'content_block_stop', 'message_delta', 'message_stop']);
  const start = events[0].message as {model: string; usage: {input_tokens: number}; content: unknown[]; id: string};
  assert.equal(start.model, 'claude-x');
  assert.equal(start.usage.input_tokens, 7);
  assert.deepEqual(start.content, []);
  assert.match(start.id, /^msg_/);
  assert.deepEqual(events[1], {type: 'content_block_start', index: 0, content_block: {type: 'text', text: ''}});
  assert.deepEqual(events[2], {type: 'content_block_delta', index: 0, delta: {type: 'text_delta', text: 'Hello'}});
  assert.deepEqual(events[5], {type: 'message_delta', delta: {stop_reason: 'end_turn', stop_sequence: null}, usage: {output_tokens: 4, input_tokens: 10, cache_read_input_tokens: 2}});
});

test('chat stream: text followed by a single tool call', async () => {
  const events = await collect(chatStreamToAnthropic(sseFrom(fixture('chat-tool.sse')), {model: 'm'}));
  checkSequence(events);
  assert.deepEqual(events[4], {type: 'content_block_start', index: 1, content_block: {type: 'tool_use', id: 'call_abc', name: 'Read', input: {}}});
  const jsonDeltas = events.filter(e => (e.delta as {type?: string})?.type === 'input_json_delta').map(e => (e.delta as {partial_json: string}).partial_json);
  assert.deepEqual(jsonDeltas, ['{"file_', 'path":"/tmp/a.txt"}']);
  const message = await fold(events);
  assert.deepEqual(message.content, [{type: 'text', text: 'Let me check.'}, {type: 'tool_use', id: 'call_abc', name: 'Read', input: {file_path: '/tmp/a.txt'}}]);
  assert.equal(message.stop_reason, 'tool_use');
  assert.equal(message.usage.output_tokens, 9);
});

test('chat stream: parallel (interleaved) tool calls become separate complete tool_use blocks', async () => {
  const events = await collect(chatStreamToAnthropic(sseFrom(fixture('chat-parallel-tools.sse')), {model: 'm'}));
  checkSequence(events);
  const starts = events.filter(e => e.type === 'content_block_start').map(e => e.content_block);
  assert.deepEqual(starts, [
    {type: 'tool_use', id: 'call_1', name: 'Glob', input: {}},
    {type: 'tool_use', id: 'call_2', name: 'Grep', input: {}},
    {type: 'tool_use', id: 'call_3', name: 'Bash', input: {}},
  ]);
  const message = await fold(events);
  assert.deepEqual(message.content.map(b => b.type === 'tool_use' ? b.input : null), [{pattern: '*.ts'}, {pattern: 'TODO'}, {command: 'ls'}]);
  assert.equal(message.stop_reason, 'tool_use');
  assert.equal(message.usage.input_tokens, 50);
});

test('chat stream: mid-stream error emits an Anthropic error event and ends', async () => {
  const events = await collect(chatStreamToAnthropic(sseFrom(fixture('chat-error.sse')), {model: 'm'}));
  checkSequence(events);
  assert.deepEqual(events.at(-1), {type: 'error', error: {type: 'overloaded_error', message: 'The server is overloaded, please retry'}});
  assert.ok(!events.some(e => e.type === 'message_stop'));
});

test('chat stream: truncated upstream and length finish', async () => {
  const truncated = await collect(chatStreamToAnthropic(sseFrom('data: {"choices":[{"delta":{"content":"x"}}]}\n\n'), {model: 'm'}));
  assert.equal(truncated.at(-1)?.type, 'error');
  const length = await collect(chatStreamToAnthropic(sseFrom('data: {"choices":[{"delta":{"content":"x"},"finish_reason":"length"}]}\n\ndata: [DONE]\n\n'), {model: 'm'}));
  assert.equal((length.at(-2)?.delta as {stop_reason: string}).stop_reason, 'max_tokens');
  async function* failing(): AsyncGenerator<SseEvent> { yield {data: '{"choices":[{"delta":{"content":"x"}}]}'}; throw new Error('socket hang up'); }
  const broken = await collect(chatStreamToAnthropic(failing(), {model: 'm'}));
  checkSequence(broken);
  assert.deepEqual(broken.at(-1)?.error, {type: 'api_error', message: 'Upstream stream interrupted: socket hang up'});
});

test('chat stream: tool name arriving after the first fragment, missing index', async () => {
  const text = [
    'data: {"choices":[{"delta":{"tool_calls":[{"id":"c1","function":{"arguments":"{\\"a\\""}}]}}]}',
    'data: {"choices":[{"delta":{"tool_calls":[{"function":{"name":"T","arguments":":1}"}}]}}]}',
    'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}',
    'data: [DONE]', '',
  ].join('\n\n');
  const events = await collect(chatStreamToAnthropic(sseFrom(text), {model: 'm'}));
  checkSequence(events);
  const message = await fold(events);
  assert.deepEqual(message.content, [{type: 'tool_use', id: 'c1', name: 'T', input: {a: 1}}]);
  assert.equal(message.stop_reason, 'tool_use'); // provider said "stop" but returned tool calls
});

// ---------------------------------------------------------------- Responses streaming

test('responses stream: plain text (reasoning item dropped)', async () => {
  const events = await collect(responsesStreamToAnthropic(sseFrom(fixture('responses-text.sse')), {model: 'm'}));
  checkSequence(events);
  assert.deepEqual(events.map(e => e.type), ['message_start', 'content_block_start', 'content_block_delta', 'content_block_delta', 'content_block_stop', 'message_delta', 'message_stop']);
  assert.deepEqual(events.at(-2), {type: 'message_delta', delta: {stop_reason: 'end_turn', stop_sequence: null}, usage: {output_tokens: 4, input_tokens: 10, cache_read_input_tokens: 2}});
  assert.deepEqual((await fold(events)).content, [{type: 'text', text: 'Hello, world!'}]);
});

test('responses stream: text then single function call', async () => {
  const events = await collect(responsesStreamToAnthropic(sseFrom(fixture('responses-tool.sse')), {model: 'm'}));
  checkSequence(events);
  const message = await fold(events);
  assert.deepEqual(message.content, [{type: 'text', text: 'Let me check.'}, {type: 'tool_use', id: 'call_abc', name: 'Read', input: {file_path: '/tmp/a.txt'}}]);
  assert.equal(message.stop_reason, 'tool_use');
  const jsonDeltas = events.filter(e => (e.delta as {type?: string})?.type === 'input_json_delta').length;
  assert.equal(jsonDeltas, 2, 'arguments.done must not duplicate streamed deltas');
});

test('responses stream: parallel function calls (including done-only arguments)', async () => {
  const events = await collect(responsesStreamToAnthropic(sseFrom(fixture('responses-parallel-tools.sse')), {model: 'm'}));
  checkSequence(events);
  const message = await fold(events);
  assert.deepEqual(message.content, [
    {type: 'tool_use', id: 'call_1', name: 'Glob', input: {pattern: '*.ts'}},
    {type: 'tool_use', id: 'call_2', name: 'Grep', input: {pattern: 'TODO'}},
    {type: 'tool_use', id: 'call_3', name: 'Bash', input: {command: 'ls'}},
  ]);
  assert.equal(message.stop_reason, 'tool_use');
});

test('responses stream: response.failed and error events', async () => {
  const events = await collect(responsesStreamToAnthropic(sseFrom(fixture('responses-error.sse')), {model: 'm'}));
  checkSequence(events);
  assert.deepEqual(events.at(-1), {type: 'error', error: {type: 'api_error', message: 'The model crashed'}});
  const rate = await collect(responsesStreamToAnthropic(sseFrom('event: error\ndata: {"type":"error","code":"rate_limit_exceeded","message":"slow down"}\n\n'), {model: 'm'}));
  assert.deepEqual(rate.at(-1), {type: 'error', error: {type: 'rate_limit_error', message: 'slow down'}});
  const cut = await collect(responsesStreamToAnthropic(sseFrom('data: {"type":"response.output_text.delta","output_index":0,"delta":"x"}\n\n'), {model: 'm'}));
  checkSequence(cut);
  assert.equal(cut.at(-1)?.type, 'error');
});

test('responses stream: incomplete (max_output_tokens) maps to max_tokens', async () => {
  const text = [
    'data: {"type":"response.output_text.delta","output_index":0,"delta":"abc"}',
    'data: {"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"usage":{"input_tokens":3,"output_tokens":16}}}', '',
  ].join('\n\n');
  const events = await collect(responsesStreamToAnthropic(sseFrom(text), {model: 'm'}));
  checkSequence(events);
  assert.equal((events.at(-2)?.delta as {stop_reason: string}).stop_reason, 'max_tokens');
});

// ---------------------------------------------------------------- non-stream

test('non-stream chat response conversion', () => {
  const message = chatResponseToAnthropic({
    id: 'x', choices: [{message: {content: 'Hi', tool_calls: [
      {id: 'c1', type: 'function', function: {name: 'A', arguments: '{"x":1}'}},
      {id: 'c2', type: 'function', function: {name: 'B', arguments: '{oops'}},
    ]}, finish_reason: 'tool_calls'}],
    usage: {prompt_tokens: 10, completion_tokens: 5},
  }, 'claude-y');
  assert.equal(message.type, 'message');
  assert.equal(message.role, 'assistant');
  assert.equal(message.model, 'claude-y');
  assert.equal(message.stop_sequence, null);
  assert.equal(message.stop_reason, 'tool_use');
  assert.deepEqual(message.content, [
    {type: 'text', text: 'Hi'},
    {type: 'tool_use', id: 'c1', name: 'A', input: {x: 1}},
    {type: 'tool_use', id: 'c2', name: 'B', input: {_raw: '{oops'}},
  ]);
  assert.deepEqual(message.usage, {input_tokens: 10, output_tokens: 5});
  assert.equal(chatResponseToAnthropic({choices: [{message: {content: 'x'}, finish_reason: 'length'}]}, 'm').stop_reason, 'max_tokens');
  assert.equal(chatResponseToAnthropic({choices: [{message: {content: 'x'}, finish_reason: 'content_filter'}]}, 'm').stop_reason, 'end_turn');
});

test('non-stream responses conversion', () => {
  const message = responsesResponseToAnthropic({
    status: 'completed',
    output: [
      {type: 'reasoning', summary: []},
      {type: 'message', content: [{type: 'output_text', text: 'Hi'}]},
      {type: 'function_call', call_id: 'call_1', name: 'A', arguments: '{"x":1}'},
    ],
    usage: {input_tokens: 10, output_tokens: 5, input_tokens_details: {cached_tokens: 4}},
  }, 'm');
  assert.deepEqual(message.content, [{type: 'text', text: 'Hi'}, {type: 'tool_use', id: 'call_1', name: 'A', input: {x: 1}}]);
  assert.equal(message.stop_reason, 'tool_use');
  assert.deepEqual(message.usage, {input_tokens: 6, output_tokens: 5, cache_read_input_tokens: 4});
  assert.equal(responsesResponseToAnthropic({status: 'incomplete', incomplete_details: {reason: 'max_output_tokens'}, output: []}, 'm').stop_reason, 'max_tokens');
});

test('messageToStreamEvents round-trips through streamToMessage', async () => {
  const original = chatResponseToAnthropic({choices: [{message: {content: 'Hi', tool_calls: [{id: 'c1', function: {name: 'A', arguments: '{"x":1}'}}]}, finish_reason: 'tool_calls'}], usage: {prompt_tokens: 3, completion_tokens: 2}}, 'm');
  const events = messageToStreamEvents(original);
  checkSequence(events);
  const back = await fold(events);
  assert.deepEqual(back.content, original.content);
  assert.equal(back.stop_reason, 'tool_use');
});

test('mapFinishReason', () => {
  assert.equal(mapFinishReason('stop', false), 'end_turn');
  assert.equal(mapFinishReason('length', true), 'max_tokens');
  assert.equal(mapFinishReason('tool_calls', false), 'tool_use');
  assert.equal(mapFinishReason('function_call', false), 'tool_use');
  assert.equal(mapFinishReason('content_filter', false), 'end_turn');
});

// ---------------------------------------------------------------- errors, SSE parsing, tokens

test('mapError maps statuses and forwards retry-after', () => {
  const table: [number, string][] = [
    [400, 'invalid_request_error'], [401, 'authentication_error'], [403, 'permission_error'], [404, 'not_found_error'],
    [413, 'request_too_large'], [422, 'invalid_request_error'], [429, 'rate_limit_error'], [500, 'api_error'],
    [502, 'api_error'], [503, 'api_error'], [529, 'overloaded_error'],
  ];
  for (const [status, type] of table) {
    const mapped = mapError(status, 'boom');
    assert.equal(mapped.status, status);
    assert.deepEqual(mapped.body, {type: 'error', error: {type, message: 'boom'}});
  }
  assert.deepEqual(mapError(429, 'x', new Headers({'retry-after': '12'})).headers, {'retry-after': '12'});
  assert.deepEqual(mapError(500, 'x', new Headers()).headers, {});
});

test('SSE parser handles CRLF, split chunks, comments and multi-line data', () => {
  const parser = new SseParser();
  const out = [
    ...parser.push(': keepalive\r\nevent: a\r'),
    ...parser.push('\ndata: {"x":\r\ndata: 1}\r\n\r\ndata: second'),
    ...parser.push('\n\ndata: tail'),
    ...parser.end(),
  ];
  assert.deepEqual(out, [{event: 'a', data: '{"x":\n1}'}, {event: undefined, data: 'second'}, {event: undefined, data: 'tail'}]);
});

test('estimateTokens counts text and gives images a fixed cost', () => {
  const text = estimateTokens({system: 'abcd', messages: [{role: 'user', content: 'efghijkl'}]});
  assert.equal(text, 3);
  const withImage = estimateTokens({messages: [{role: 'user', content: [{type: 'image', source: {type: 'base64', media_type: 'image/png', data: 'A'.repeat(100000)}}]}]});
  assert.equal(withImage, 1600);
  assert.ok(estimateTokens(sampleRequest) > 20);
});

test('normalizeBaseUrl strips trailing slash and /v1', () => {
  assert.equal(normalizeBaseUrl('https://api.example.test/v1/'), 'https://api.example.test');
  assert.equal(normalizeBaseUrl('https://api.example.test/openai'), 'https://api.example.test/openai');
  assert.throws(() => normalizeBaseUrl('ftp://x'));
  assert.throws(() => normalizeBaseUrl('not a url'));
});

// ---------------------------------------------------------------- HTTP server (end to end)

interface Captured { url: string; init: RequestInit; body: Record<string, unknown> }

function fakeFetch(respond: (c: Captured) => Response | Promise<Response>, captured: Captured[] = []): typeof fetch {
  return (async (input: string | URL | Request, init?: RequestInit) => {
    const c: Captured = {url: String(input), init: init ?? {}, body: JSON.parse(String(init?.body ?? '{}')) as Record<string, unknown>};
    captured.push(c);
    return respond(c);
  }) as typeof fetch;
}

const sseResponse = (text: string) => new Response(byteStream(text), {status: 200, headers: {'content-type': 'text/event-stream'}});

test('server: auth is required and timing-safe; 404 shape; count_tokens', async t => {
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL, fetch: fakeFetch(() => assert.fail('no upstream call expected'))});
  t.after(() => adapter.close());
  assert.match(adapter.url, /^http:\/\/127\.0\.0\.1:\d+$/);
  assert.match(adapter.token, /^[0-9a-f]{64}$/);

  const body = JSON.stringify({model: 'm', messages: [{role: 'user', content: 'x'.repeat(40)}]});
  for (const headers of [{}, {'x-api-key': 'wrong'}, {authorization: 'Bearer ' + adapter.token.slice(0, -1)}] as Record<string, string>[]) {
    const res = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'content-type': 'application/json', ...headers}, body});
    assert.equal(res.status, 401);
    const json = await res.json() as {type: string; error: {type: string; message: string}};
    assert.equal(json.type, 'error');
    assert.equal(json.error.type, 'authentication_error');
    assert.ok(!JSON.stringify(json).includes(CREDENTIAL));
  }

  const notFound = await fetch(adapter.url + '/v1/models', {headers: {'x-api-key': adapter.token}});
  assert.equal(notFound.status, 404);
  assert.equal((await notFound.json() as {error: {type: string}}).error.type, 'not_found_error');

  for (const headers of [{'x-api-key': adapter.token}, {authorization: `Bearer ${adapter.token}`}] as Record<string, string>[]) {
    const res = await fetch(adapter.url + '/v1/messages/count_tokens?beta=true', {method: 'POST', headers: {...headers, 'anthropic-version': '2023-06-01', 'anthropic-beta': 'x'}, body});
    assert.equal(res.status, 200);
    assert.deepEqual(await res.json(), {input_tokens: 10});
  }
});

test('server: end-to-end streaming over Chat Completions', async t => {
  const captured: Captured[] = [];
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test/base', credential: CREDENTIAL, fetch: fakeFetch(() => sseResponse(fixture('chat-parallel-tools.sse')), captured)});
  t.after(() => adapter.close());
  const res = await fetch(adapter.url + '/v1/messages?beta=true', {
    method: 'POST',
    headers: {'x-api-key': adapter.token, 'content-type': 'application/json', 'anthropic-version': '2023-06-01'},
    body: JSON.stringify({...sampleRequest, stream: true}),
  });
  assert.equal(res.status, 200);
  assert.match(res.headers.get('content-type') ?? '', /text\/event-stream/);
  const text = await res.text();
  assert.match(text, /^event: message_start\ndata: \{/);
  const events = parseSseText(text).map(e => { const parsed = JSON.parse(e.data) as AnthropicStreamEvent; assert.equal(e.event, parsed.type); return parsed; });
  checkSequence(events);
  const message = await fold(events);
  assert.equal(message.content.length, 3);
  assert.equal(message.stop_reason, 'tool_use');

  assert.equal(captured.length, 1);
  assert.equal(captured[0].url, 'https://up.test/base/v1/chat/completions');
  const headers = captured[0].init.headers as Record<string, string>;
  assert.equal(headers.authorization, `Bearer ${CREDENTIAL}`);
  assert.ok(!Object.keys(headers).some(h => h.startsWith('anthropic') || h === 'x-api-key'));
  assert.equal(captured[0].body.model, 'gpt-4.1');
  assert.equal(captured[0].body.stream, true);
});

test('server: end-to-end streaming and non-stream over Responses, with update()', async t => {
  const captured: Captured[] = [];
  const adapter = await startProtocolAdapter({
    protocol: 'openai-chat', baseUrl: 'https://wrong.test', credential: 'old-credential',
    fetch: fakeFetch(c => c.body.stream
      ? sseResponse(fixture('responses-tool.sse'))
      : Response.json({status: 'completed', output: [{type: 'message', content: [{type: 'output_text', text: 'plain'}]}], usage: {input_tokens: 2, output_tokens: 1}}), captured),
  });
  t.after(() => adapter.close());
  adapter.update({protocol: 'openai-responses', baseUrl: 'https://up.test/v1', credential: CREDENTIAL});
  const headers = {authorization: `Bearer ${adapter.token}`, 'content-type': 'application/json'};

  const streamed = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers, body: JSON.stringify({...sampleRequest, stream: true})});
  const events = parseSseText(await streamed.text()).map(e => JSON.parse(e.data) as AnthropicStreamEvent);
  checkSequence(events);
  assert.deepEqual((await fold(events)).content[1], {type: 'tool_use', id: 'call_abc', name: 'Read', input: {file_path: '/tmp/a.txt'}});
  assert.equal(captured[0].url, 'https://up.test/v1/responses');
  assert.equal(captured[0].body.store, false);
  assert.equal((captured[0].init.headers as Record<string, string>).authorization, `Bearer ${CREDENTIAL}`);

  const plain = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers, body: JSON.stringify({...sampleRequest, stream: false})});
  assert.equal(plain.status, 200);
  const message = await plain.json() as AnthropicMessage;
  assert.equal(message.type, 'message');
  assert.equal(message.model, 'gpt-4.1');
  assert.deepEqual(message.content, [{type: 'text', text: 'plain'}]);
  assert.deepEqual(message.usage, {input_tokens: 2, output_tokens: 1});
});

test('server: upstream non-stream JSON reply to a streaming request is replayed as SSE', async t => {
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL, fetch: fakeFetch(() => Response.json({choices: [{message: {content: 'hey'}, finish_reason: 'stop'}]}))});
  t.after(() => adapter.close());
  const res = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'x-api-key': adapter.token}, body: JSON.stringify({model: 'm', messages: [], stream: true})});
  const events = parseSseText(await res.text()).map(e => JSON.parse(e.data) as AnthropicStreamEvent);
  checkSequence(events);
  assert.deepEqual((await fold(events)).content, [{type: 'text', text: 'hey'}]);
});

test('server: mid-stream upstream error reaches the client as event: error', async t => {
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL, fetch: fakeFetch(() => sseResponse(fixture('chat-error.sse')))});
  t.after(() => adapter.close());
  const res = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'x-api-key': adapter.token}, body: JSON.stringify({model: 'm', messages: [], stream: true})});
  const text = await res.text();
  assert.match(text, /event: error\ndata: \{"type":"error","error":\{"type":"overloaded_error"/);
  assert.ok(!text.includes('message_stop'));
});

test('server: upstream HTTP errors keep status, map type, forward retry-after and redact the credential', async t => {
  let next: () => Response | Promise<Response> = () => new Response('');
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL, fetch: fakeFetch(() => next())});
  t.after(() => adapter.close());
  const call = () => fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'x-api-key': adapter.token}, body: JSON.stringify({model: 'm', messages: [], stream: true})});

  next = () => new Response(JSON.stringify({error: {message: 'Rate limit reached', type: 'requests'}}), {status: 429, headers: {'retry-after': '7', 'content-type': 'application/json'}});
  let res = await call();
  assert.equal(res.status, 429);
  assert.equal(res.headers.get('retry-after'), '7');
  assert.deepEqual(await res.json(), {type: 'error', error: {type: 'rate_limit_error', message: 'Rate limit reached'}});

  next = () => new Response(JSON.stringify({error: {message: `Incorrect API key provided: ${CREDENTIAL}`}}), {status: 401});
  res = await call();
  assert.equal(res.status, 401);
  const body = await res.text();
  assert.ok(!body.includes(CREDENTIAL));
  assert.match(body, /authentication_error/);

  next = () => new Response('<html>Bad gateway</html>', {status: 503});
  res = await call();
  assert.equal(res.status, 503);
  assert.deepEqual(await res.json(), {type: 'error', error: {type: 'api_error', message: '<html>Bad gateway</html>'}});

  next = () => { throw new TypeError('fetch failed', {cause: new Error('getaddrinfo ENOTFOUND up.test')}); };
  res = await call();
  assert.equal(res.status, 502);
  assert.deepEqual(await res.json(), {type: 'error', error: {type: 'api_error', message: 'Upstream request failed: fetch failed: getaddrinfo ENOTFOUND up.test'}});

  const bad = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'x-api-key': adapter.token}, body: '{not json'});
  assert.equal(bad.status, 400);
  assert.equal((await bad.json() as {error: {type: string}}).error.type, 'invalid_request_error');
});

test('server: client disconnect aborts the upstream request', async t => {
  let signal: AbortSignal | undefined;
  let upstreamCancelled = false;
  const adapter = await startProtocolAdapter({
    protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL,
    fetch: fakeFetch(c => {
      signal = c.init.signal ?? undefined;
      const encoder = new TextEncoder();
      return new Response(new ReadableStream<Uint8Array>({
        start(controller) { controller.enqueue(encoder.encode('data: {"choices":[{"delta":{"content":"hi"}}]}\n\n')); },
        cancel() { upstreamCancelled = true; },
      }), {headers: {'content-type': 'text/event-stream'}});
    }),
  });
  t.after(() => adapter.close());
  const client = new AbortController();
  const res = await fetch(adapter.url + '/v1/messages', {method: 'POST', headers: {'x-api-key': adapter.token}, body: JSON.stringify({model: 'm', messages: [], stream: true}), signal: client.signal});
  const reader = res.body!.getReader();
  const first = new TextDecoder().decode((await reader.read()).value);
  assert.match(first, /message_start/);
  client.abort();
  for (let i = 0; i < 100 && !(signal?.aborted && upstreamCancelled); i++) await new Promise(r => setTimeout(r, 10));
  assert.equal(signal?.aborted, true);
  assert.equal(upstreamCancelled, true);
});

test('server: oversized request body is rejected with 413', async t => {
  const adapter = await startProtocolAdapter({protocol: 'openai-chat', baseUrl: 'https://up.test', credential: CREDENTIAL, fetch: fakeFetch(() => assert.fail('no upstream call expected'))});
  t.after(() => adapter.close());
  const {port} = new URL(adapter.url);
  const {status, body} = await new Promise<{status: number; body: string}>((resolve, reject) => {
    const req = request({host: '127.0.0.1', port, path: '/v1/messages', method: 'POST', headers: {'x-api-key': adapter.token, 'content-length': String(33 * 1024 * 1024)}}, res => {
      let body = '';
      res.on('data', c => { body += c; });
      res.on('end', () => resolve({status: res.statusCode ?? 0, body}));
    });
    req.on('error', reject);
    req.write('{');
  });
  assert.equal(status, 413);
  assert.equal((JSON.parse(body) as {error: {type: string}}).error.type, 'request_too_large');
});
