import test, {type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp, mkdir, readFile, rm, writeFile} from 'node:fs/promises';
import {join, resolve} from 'node:path';
import {createHmac,randomUUID} from 'node:crypto';
import type {Options} from '@anthropic-ai/claude-agent-sdk';
import {createBridge, challengeProof, type BridgeOptions} from '../src/server.js';
import {SessionStore, titleFromMessage} from '../src/store.js';
import {Executor} from '../src/executor.js';
import {Redactor} from '../src/security.js';
import {ConfigManager, normalizeBaseUrl, requestUrl} from '../src/config.js';
import {DEFAULT_MODEL} from '../src/types.js';
import {BRIDGE_VERSION} from '../src/version.js';
import type {SdkQuery, PtyProcess, PtySpawnOptions} from '../src/adapters.js';
import type {AdapterOptions, ProtocolAdapter} from '../src/protocol/index.js';

const token = 'test-bridge-token-0000000000';
const headers = {authorization: 'Bearer ' + token};
const profile = {localForward:false, baseUrl: 'https://relay.example.test/v1/', authType: 'api-key' as const, model: 'relay-model', credential: '  relay-secret-credential \n', permissionMode: 'default' as const};

class MockQuery implements SdkQuery {
  private values: unknown[] = []; private wake?: () => void; private ended = false;
  push(value: unknown) {this.values.push(value); this.wake?.();}
  end() {this.ended = true; this.wake?.();}
  async *[Symbol.asyncIterator]() {while (!this.ended || this.values.length) {if (this.values.length) yield this.values.shift(); else await new Promise<void>(r => {this.wake = r;});}}
  async interrupt() {}
  close() {this.end();}
}
class MockPty implements PtyProcess {
  inputs: string[] = []; kills: string[] = []; exitOnKill = true;
  private data = new Set<(data: string) => void>(); private exits = new Set<(e: {exitCode: number}) => void>();
  write(data: string) {this.inputs.push(data);} resize() {}
  kill(signal = 'SIGTERM') {this.kills.push(signal); if (this.exitOnKill) queueMicrotask(() => this.exit(0));}
  onData(fn: (data: string) => void) {this.data.add(fn); return {dispose: () => {this.data.delete(fn);}};}
  onExit(fn: (e: {exitCode: number}) => void) {this.exits.add(fn); return {dispose: () => {this.exits.delete(fn);}};}
  output(data: string) {for (const fn of this.data) fn(data);} exit(exitCode: number) {for (const fn of [...this.exits]) fn({exitCode});}
}
async function until(predicate: () => boolean) {const end = Date.now() + 3000; while (Date.now() < end) {if (predicate()) return; await new Promise(r => setTimeout(r, 2));} assert.fail('Condition did not settle');}
async function tempDir(t: TestContext) {
  const dir = await mkdtemp(resolve('.test-state-'));
  t.after(async () => {assert.ok(dir.startsWith(resolve('.test-state-'))); await rm(dir, {recursive: true, force: true});});
  return dir;
}
async function fixture(t: TestContext, extra: Partial<BridgeOptions> = {}, env: NodeJS.ProcessEnv = {}) {
  const dir = await mkdtemp(resolve('.test-state-'));
  const cwd = join(dir, 'workspace'); await mkdir(cwd);
  const queries: {query: MockQuery; options: Options}[] = [];
  const spawns: {args: string[]; options: PtySpawnOptions; pty: MockPty}[] = [];
  const bridge = await createBridge({token, stateDir: join(dir, 'state'), workspaceRoot: cwd,
    env: {PATH: process.env.PATH, HOME: dir, BRIDGE_TOKEN: token, ...env},
    queryFactory: ({options}) => {const query = new MockQuery(); queries.push({query, options}); return query;},
    ptyFactory: (_file, args, options) => {const pty = new MockPty(); spawns.push({args, options, pty}); return pty;}, ...extra});
  await bridge.app.ready();
  t.after(async () => {await bridge.app.close(); await rm(dir, {recursive: true, force: true});});
  const request = (method: 'GET'|'POST'|'PUT'|'PATCH'|'DELETE', url: string, payload?: object) => bridge.app.inject({method, url, headers, ...(payload ? {payload} : {})});
  const create = async (mode: 'desktop'|'cli' = 'desktop', title?: string) => {
    const response = await request('POST', '/v1/sessions', {cwd, mode, ...(title === undefined ? {} : {title})});
    assert.equal(response.statusCode, 201, response.body); return response.json().id as string;
  };
  return {...bridge, dir, cwd, queries, spawns, request, create};
}

test('version constant matches package manifests', async () => {
  for (const path of ['package.json', '../../package.json']) assert.equal(JSON.parse(await readFile(path, 'utf8')).version, BRIDGE_VERSION);
  assert.equal(DEFAULT_MODEL, 'claude-sonnet-5-5');
});

test('base URL normalization and request preview per protocol', () => {
  for (const value of ['https://relay.test/v1', 'https://relay.test/v1/', 'https://relay.test/', ' https://relay.test//v1// ']) assert.equal(normalizeBaseUrl(value), 'https://relay.test');
  assert.equal(normalizeBaseUrl('https://relay.test/api/v1'), 'https://relay.test/api');
  assert.equal(requestUrl('https://relay.test/v1', 'anthropic'), 'https://relay.test/v1/messages');
  assert.equal(requestUrl('https://relay.test', 'openai-chat'), 'https://relay.test/v1/chat/completions');
  assert.equal(requestUrl('https://relay.test/', 'openai-responses'), 'https://relay.test/v1/responses');
});

test('config normalizes address, trims key, routes helper models and forces bearer for OpenAI', async t => {
  const f = await fixture(t);
  const saved = await f.request('PUT', '/v1/config', profile);
  assert.equal(saved.statusCode, 200, saved.body);
  assert.equal(saved.json().baseUrl, 'https://relay.example.test'); assert.equal(saved.json().protocol, 'anthropic');
  let env = f.config.executionEnv();
  assert.equal(env.ANTHROPIC_BASE_URL, 'https://relay.example.test'); assert.equal(env.ANTHROPIC_API_KEY, 'relay-secret-credential');
  // Relays usually serve one model, so every alias follows it unless a helper model is chosen.
  assert.equal(env.ANTHROPIC_DEFAULT_HAIKU_MODEL, 'relay-model'); assert.equal(env.ANTHROPIC_SMALL_FAST_MODEL, 'relay-model'); assert.equal(env.ANTHROPIC_DEFAULT_OPUS_MODEL, 'relay-model');
  await f.request('PUT', '/v1/config', {...profile, smallModel: 'relay-mini'});
  env = f.config.executionEnv(); assert.equal(env.ANTHROPIC_DEFAULT_HAIKU_MODEL, 'relay-mini'); assert.equal(env.ANTHROPIC_DEFAULT_SONNET_MODEL, 'relay-model');
  await f.request('PUT', '/v1/config', {...profile, smallModel: ''});
  assert.equal(f.config.publicProfile().smallModel, undefined);
  // The official endpoint keeps the CLI's own Haiku default unless the user chooses one.
  await f.request('PUT', '/v1/config', {...profile, baseUrl: 'https://api.anthropic.com/v1'});
  env = f.config.executionEnv(); assert.equal(env.ANTHROPIC_DEFAULT_HAIKU_MODEL, undefined); assert.equal(env.ANTHROPIC_DEFAULT_OPUS_MODEL, undefined);
  const openai = await f.request('PUT', '/v1/config', {...profile, protocol: 'openai-chat', authType: 'api-key'});
  assert.equal(openai.json().authType, 'api-key');
  const invalid = await f.request('PUT', '/v1/config', {...profile, baseUrl: 'ftp://relay.test'});
  assert.equal(invalid.statusCode, 400); assert.equal(invalid.json().error.code, 'VALIDATION_ERROR'); assert.equal(invalid.json().error.field, 'baseUrl');
  assert.equal((await f.request('PUT', '/v1/config', {...profile, credential: '   '})).json().error.field, 'credential');
});

test('OpenAI profiles run the CLI through the loopback adapter, which never sees the bridge token', async t => {
  const started: AdapterOptions[] = []; const updates: unknown[] = []; let closed = 0;
  const adapterStarter = async (options: AdapterOptions): Promise<ProtocolAdapter> => {
    started.push(options);
    return {url: 'http://127.0.0.1:45678', token: 'adapter-token-'.padEnd(40, 'x'), update: value => {updates.push(value);}, close: async () => {closed++;}};
  };
  const f = await fixture(t, {adapterStarter});
  await f.request('PUT', '/v1/config', {...profile, protocol: 'openai-responses', authType: 'bearer'});
  const id = await f.create();
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'hi'})).statusCode, 200);
  assert.equal(started.length, 1);
  assert.deepEqual({protocol: started[0]!.protocol, baseUrl: started[0]!.baseUrl, credential: started[0]!.credential}, {protocol: 'openai-responses', baseUrl: 'https://relay.example.test', credential: 'relay-secret-credential'});
  const env = f.queries[0]!.options.env!;
  assert.equal(env.ANTHROPIC_BASE_URL, 'http://127.0.0.1:45678'); assert.equal(env.ANTHROPIC_API_KEY, 'adapter-token-'.padEnd(40, 'x'));
  assert.equal(env.ANTHROPIC_AUTH_TOKEN, undefined);
  assert.ok(!JSON.stringify(env).includes('relay-secret-credential'));
  f.queries[0]!.query.end(); await until(() => f.store.get(id).status === 'idle');
  await f.request('PUT', '/v1/config', {...profile, protocol: 'openai-chat', credential: 'rotated-credential'});
  assert.deepEqual(updates.at(-1), {authType:'api-key',diagnostics:f.config.diagnostics,protocol: 'openai-chat', baseUrl: 'https://relay.example.test', credential: 'rotated-credential'});
  await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'again'}); assert.equal(started.length, 1);
  f.queries[1]!.query.end(); await until(() => f.store.get(id).status === 'idle');
  await f.app.close(); assert.equal(closed, 1);
});

test('challenge proves token possession without authentication; tokens must be 24+ characters', async t => {
  const f = await fixture(t);
  const nonce = 'ab'.repeat(16);
  const response = await f.app.inject({url: '/v1/challenge?nonce=' + nonce});
  assert.equal(response.statusCode, 200);
  assert.equal(response.json().proof, createHmac('sha256', token).update('claude-code-go-health:' + nonce).digest('hex'));
  assert.equal(response.json().proof, challengeProof(token, nonce)); assert.ok(!response.body.includes(token));
  assert.equal((await f.app.inject({url: '/v1/challenge?nonce=short'})).statusCode, 400);
  assert.equal((await f.app.inject({method: 'POST', url: '/v1/challenge?nonce=' + nonce})).statusCode, 401);
  const health = await f.request('GET', '/v1/health');
  assert.equal(health.json().version, BRIDGE_VERSION); assert.equal(health.json().capabilities.phone, false);
  await assert.rejects(createBridge({token: 'x'.repeat(20), stateDir: join(f.dir, 'other')}), /24 characters/);
});

test('sessions auto-title from the first message, rename and delete with their executor', async t => {
  const f = await fixture(t);
  await f.request('PUT', '/v1/config', profile);
  const id = await f.create();
  assert.equal(f.store.get(id).title, ''); assert.equal(f.store.get(id).autoTitle, true);
  await f.request('POST', '/v1/sessions/' + id + '/messages', {text: '  Fix the login crash on Android 14\nwith details'});
  assert.equal(f.store.get(id).title, 'Fix the login crash on Android 14');
  await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'second'});
  assert.equal(f.store.get(id).title, 'Fix the login crash on Android 14');
  assert.equal(titleFromMessage('x'.repeat(80)).length, 40);
  const named = await f.create('desktop', 'Named');
  assert.equal(f.store.get(named).title, 'Named'); assert.equal(f.store.get(named).autoTitle, undefined);
  const renamed = await f.request('PATCH', '/v1/sessions/' + id, {title: '  Login crash  '});
  assert.equal(renamed.statusCode, 200); assert.equal(renamed.json().title, 'Login crash');
  assert.equal((await f.request('PATCH', '/v1/sessions/' + id, {title: ' '})).json().error.field, 'title');
  const deleted = await f.request('DELETE', '/v1/sessions/' + id);
  assert.equal(deleted.statusCode, 200, deleted.body);
  assert.equal((await f.request('GET', '/v1/sessions/' + id)).statusCode, 404);
  assert.deepEqual(f.store.list().map(s => s.id), [named]);
  f.store.flush();
  const reloaded = JSON.parse(await readFile(join(f.dir, 'state', 'sessions.json'), 'utf8')) as {id: string}[];
  assert.deepEqual(reloaded.map(s => s.id), [named]);
});

test('store batches writes, compacts by appending and recovers stale or reused-PID locks', async t => {
  const dir = await tempDir(t); const redactor = new Redactor();
  let store = new SessionStore(dir, redactor, 4, {flushIntervalMs: 60_000});
  const s = store.create(dir, 'desktop'); store.flush();
  const path = join(dir, 'events', s.id + '.jsonl');
  const before = await readFile(path, 'utf8');
  for (let i = 0; i < 20; i++) store.append(s.id, 'text_delta', {text: String(i)});
  assert.equal(await readFile(path, 'utf8'), before, 'appends are batched until flush');
  store.close();
  const lines = (await readFile(path, 'utf8')).trim().split('\n');
  assert.ok(lines.length <= 4 * 2 + 64); assert.equal(JSON.parse(lines.at(-1)!).payload.text, '19');
  // A crashed bridge leaves its lock: an empty file, PID 0 or our own reused PID must not block forever.
  for (const content of ['', '0', 'garbage', String(process.pid), '999999999']) {
    await writeFile(join(dir, 'bridge.lock'), content);
    store = new SessionStore(dir, redactor, 4);
    assert.equal(store.replay(s.id).latestSeq, 21); store.close();
  }
  store = new SessionStore(dir, redactor, 4);
  assert.throws(() => new SessionStore(dir, redactor, 4), /Another bridge/);
  store.close();
});

test('CLI uses --session-id until a turn is submitted, retries a failed resume and seeds first-run config', async t => {
  const configDir = await tempDir(t);
  const f = await fixture(t, {}, {CLAUDE_CONFIG_DIR: configDir});
  await f.request('PUT', '/v1/config', profile);
  const id = await f.create('cli');
  await f.executor.terminal(id);
  const claudeId = f.store.get(id).claudeSessionId!;
  assert.deepEqual(f.spawns[0]!.args.slice(0, 2), ['--session-id', claudeId]);
  assert.ok(!f.spawns[0]!.args.includes('--mcp-config'), 'phone MCP is not registered without an RPC token');
  assert.equal(f.store.get(id).claudeSessionConfirmed, false);
  const seeded = JSON.parse(await readFile(join(configDir, '.claude.json'), 'utf8'));
  assert.equal(seeded.hasCompletedOnboarding, true); assert.ok(seeded.theme);
  assert.deepEqual(seeded.customApiKeyResponses.approved, ['relay-secret-credential'.slice(-20)]);
  assert.equal(seeded.projects[f.store.get(id).cwd].hasTrustDialogAccepted, true);
  // Leaving before the first turn: reopening must not --resume a transcript that was never written.
  await f.executor.interrupt(id); await f.executor.terminal(id);
  assert.deepEqual(f.spawns[1]!.args.slice(0, 2), ['--session-id', claudeId]);
  const handle = await f.executor.terminal(id); handle.write('hello\r');
  assert.equal(f.store.get(id).claudeSessionConfirmed, true);
  await f.executor.interrupt(id); await f.executor.terminal(id);
  assert.deepEqual(f.spawns[2]!.args.slice(0, 2), ['--resume', claudeId]);
  // The transcript is missing after all: the CLI exits at once and is relaunched with --session-id.
  f.spawns[2]!.pty.exit(1);
  await until(() => f.spawns.length === 4);
  assert.deepEqual(f.spawns[3]!.args.slice(0, 2), ['--session-id', claudeId]);
  assert.equal(f.store.get(id).status, 'running');
  const retried = await f.executor.terminal(id); retried.write('x'); assert.deepEqual(f.spawns[3]!.pty.inputs, ['x']);
  await f.executor.interrupt(id);
  const preserved = JSON.parse(await readFile(join(configDir, '.claude.json'), 'utf8'));
  assert.equal(preserved.customApiKeyResponses.approved.length, 1);
});

test('terminal output is coalesced and concurrent terminal attaches share one start', async t => {
  const f = await fixture(t, {}, {});
  await f.request('PUT', '/v1/config', profile);
  const id = await f.create('cli');
  const [a, b] = await Promise.all([f.executor.terminal(id), f.executor.terminal(id)]);
  assert.equal(a, b); assert.equal(f.spawns.length, 1);
  f.spawns[0]!.pty.output('\x1b[?1049h');
  for (const part of ['a', 'b', 'c']) f.spawns[0]!.pty.output(part);
  await until(() => f.store.replay(id).events.some(e => e.type === 'terminal_output'));
  assert.deepEqual(f.store.replay(id).events.filter(e => e.type === 'terminal_output').map(e => e.payload.data), ['\x1b[?1049habc']);
  await f.executor.interrupt(id);
});

test('idle CLIs stop after detaching and the CLI cap stops the longest-idle one first', async t => {
  const f = await fixture(t, {cliIdleMs: 30, maxCli: 2});
  await f.request('PUT', '/v1/config', profile);
  const first = await f.create('cli'), second = await f.create('cli'), third = await f.create('cli');
  const detachFirst = f.executor.attach(first); await f.executor.terminal(first);
  const detachSecond = f.executor.attach(second); await f.executor.terminal(second);
  detachFirst();
  await until(() => f.store.get(first).status === 'idle');
  assert.ok(f.store.replay(first).events.some(e => e.payload.idleStop === true));
  await f.executor.terminal(first); f.executor.attach(first);
  // Both running CLIs are attached, so a third cannot start.
  await assert.rejects(f.executor.terminal(third), /Too many terminals/);
  detachSecond(); f.executor.attach(third);
  await f.executor.terminal(third);
  assert.equal(f.store.get(second).status, 'idle'); assert.equal(f.store.get(third).status, 'running');
  await f.executor.close();
});

test('config manager seeds nothing without an isolated CLAUDE_CONFIG_DIR', async t => {
  const dir = await tempDir(t);
  const config = new ConfigManager(join(dir, 'state'), new Redactor(), {HOME: dir});
  config.update({...profile});
  config.seedCliConfig(dir, config.executionEnv());
  await assert.rejects(readFile(join(dir, '.claude.json'), 'utf8'), /ENOENT/);
});

const line = (entry: object) => JSON.stringify(entry) + '\n';
const transcriptDir = (configDir: string, cwd: string) => join(configDir, 'projects', cwd.replace(/[^a-zA-Z0-9]/g, '-'));

test('turns typed in the CLI are imported from the Claude transcript into the desktop timeline', async t => {
  const configDir = await tempDir(t);
  const f = await fixture(t, {}, {CLAUDE_CONFIG_DIR: configDir});
  await f.request('PUT', '/v1/config', profile);
  const id = await f.create('cli');
  await f.executor.terminal(id);
  const claudeId = f.store.get(id).claudeSessionId!;
  assert.equal(f.store.get(id).transcriptOffset, 0);
  await f.executor.interrupt(id);
  assert.equal(f.store.get(id).transcriptOffset, undefined);
  // A turn that already existed before this CLI run (e.g. from the desktop) is not imported again.
  const dir = transcriptDir(configDir, f.cwd); await mkdir(dir, {recursive: true});
  const path = join(dir, claudeId + '.jsonl');
  await writeFile(path, line({type: 'user', uuid: 'u0', message: {role: 'user', content: 'desktop turn'}}));
  const before = f.store.replay(id).latestSeq;
  (await f.executor.terminal(id)).write('hello\r');
  await writeFile(path, [
    line({type: 'user', uuid: 'u1', message: {role: 'user', content: 'Explain the build\nin detail'}}),
    line({type: 'user', isMeta: true, uuid: 'm1', message: {role: 'user', content: 'internal caveat'}}),
    line({type: 'assistant', uuid: 'a1', message: {role: 'assistant', content: [{type: 'thinking', thinking: 'hmm'}, {type: 'text', text: 'Reading files'}, {type: 'tool_use', id: 'toolu_1', name: 'Read', input: {file_path: 'a.ts'}}]}}),
    line({type: 'user', uuid: 'u2', message: {role: 'user', content: [{type: 'tool_result', tool_use_id: 'toolu_1', content: 'file body'}]}}),
    line({type: 'assistant', isSidechain: true, uuid: 's1', message: {role: 'assistant', content: [{type: 'text', text: 'subagent'}]}}),
    line({type: 'assistant', uuid: 'a2', message: {role: 'assistant', content: [{type: 'text', text: 'Done.'}]}}),
    line({type: 'user', uuid: 'u3', message: {role: 'user', content: '<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args>opus</command-args>'}}),
    line({type: 'user', uuid: 'u4', message: {role: 'user', content: '<local-command-stdout>Set model</local-command-stdout>'}}),
    line({type: 'summary', summary: 'x'}),
    '{"type":"user","message":',
  ].join(''), {flag: 'a'});
  await f.executor.switchMode(id, 'desktop');
  const imported = f.store.replay(id, before).events.filter(e => e.payload.source === 'cli').map(e => [e.type, e.payload.text ?? e.payload.name ?? e.payload.content]);
  assert.deepEqual(imported, [
    ['user_message', 'Explain the build\nin detail'], ['assistant_message', 'Reading files'], ['tool_start', 'Read'],
    ['tool_result', 'file body'], ['assistant_message', 'Done.'], ['user_message', '/model opus'],
  ]);
  // Imported before the idle status, so the desktop reducer ends the turn.
  const events = f.store.replay(id, before).events;
  assert.ok(events.findIndex(e => e.payload.source === 'cli') < events.findLastIndex(e => e.type === 'status'));
  assert.equal(f.store.get(id).title, 'Explain the build');
  assert.ok(f.store.get(id).transcriptOffset !== undefined, 'retry an incomplete final line');
});

test('a CLI interrupted by a bridge crash is imported when the bridge starts again', async t => {
  const dir = await tempDir(t), configDir = join(dir, 'claude'), redactor = new Redactor();
  let store = new SessionStore(join(dir, 'state'), redactor);
  const s = store.create(join(dir, 'work'), 'cli');
  const claudeId = '6f1c2b52-8a7e-4d43-9f3b-2a1d5e8c7b90';
  store.update(s.id, {claudeSessionId: claudeId, claudeSessionConfirmed: true, transcriptOffset: 0});
  store.close();
  // Folder names for long or symlinked paths differ from the cwd; the session file is still found.
  await mkdir(join(configDir, 'projects', 'other-name'), {recursive: true});
  await writeFile(join(configDir, 'projects', 'other-name', claudeId + '.jsonl'), line({type: 'user', message: {role: 'user', content: 'typed before the crash'}}));
  store = new SessionStore(join(dir, 'state'), redactor);
  new Executor(store, new ConfigManager(join(dir, 'state'), redactor, {HOME: dir, CLAUDE_CONFIG_DIR: configDir}));
  assert.deepEqual(store.replay(s.id).events.filter(e => e.type === 'user_message').map(e => e.payload.text), ['typed before the crash']);
  assert.equal(store.get(s.id).transcriptOffset, undefined);
  store.close();
});

test('an interrupted append is retried on restart and desktop clear survives another restart', async t => {
  const dir = await tempDir(t), cwd = join(dir,'workspace'), state = join(dir,'state');
  const env = {CLAUDE_CONFIG_DIR:join(dir,'config')}, redactor = new Redactor();
  const project = transcriptDir(env.CLAUDE_CONFIG_DIR,cwd), root = randomUUID();
  await mkdir(project,{recursive:true});
  const path = join(project,root+'.jsonl');
  const open = () => {
    const store = new SessionStore(state,redactor);
    return new Executor(store,new ConfigManager(state,redactor,env));
  };
  let executor = open();
  const {id} = executor.store.create(cwd,'desktop','Retained');
  executor.store.update(id,{claudeSessionId:root,transcriptOffset:0,transcriptStarted:Date.now()});
  executor.store.close();
  await writeFile(path,line({type:'user',uuid:randomUUID(),message:{content:'first'}})+'{"type":"assistant",');
  executor = open();
  assert.equal(executor.store.get(id).transcriptOffset,0);
  assert.equal(executor.store.replay(id).events.filter(e => e.payload.source === 'cli').length,1);
  executor.store.close();
  await writeFile(path,'"message":{"content":"second"}}\n',{flag:'a'});
  executor = open();
  assert.equal(executor.store.get(id).transcriptOffset,undefined);
  assert.deepEqual(executor.store.replay(id).events.filter(e => e.payload.source === 'cli').map(e => e.payload.text),['first','second']);
  await assert.rejects(executor.command(id,'/clear',false),{code:'INVALID_COMMAND'});
  assert.equal(executor.store.get(id).claudeSessionId,root);
  await executor.command(id,'/clear',true);
  executor.store.close();
  executor = open();
  assert.equal(executor.store.get(id).claudeSessionId,undefined);
  assert.equal(executor.store.get(id).title,'Retained');
  assert.equal(executor.store.replay(id).events.filter(e => e.type === 'context_cleared').length,1);
  executor.store.close();
});

test('a successful clear receipt without a successor starts the SDK fresh', async t => {
  const configDir = await tempDir(t);
  const f = await fixture(t,{}, {CLAUDE_CONFIG_DIR:configDir});
  await f.request('PUT','/v1/config',profile);
  const id = await f.create('cli');
  await f.executor.terminal(id);
  const root = f.store.get(id).claudeSessionId!;
  const dir = transcriptDir(configDir,f.cwd);
  await mkdir(dir,{recursive:true});
  await writeFile(join(dir,root+'.jsonl'),line({type:'system',subtype:'local_command',commandRun:{command:'clear'},
    uuid:randomUUID(),sessionId:root,cwd:f.cwd,content:'<local-command-stdout></local-command-stdout>'}));
  await f.executor.interrupt(id);
  await f.executor.switchMode(id,'desktop');
  await f.executor.startMessage(id,'after clear');
  assert.equal(f.queries[0]!.options.resume,undefined);
  assert.equal(f.queries[0]!.options.sessionId,undefined);
  assert.equal(f.store.replay(id).events.filter(e => e.type === 'context_cleared').length,1);
  f.queries[0]!.query.end();
});

test('2.1.337 chains launch-linked clears and a history-linked clear-only file without crossing sessions',async t=>{
  const configDir = await tempDir(t);
  const f = await fixture(t,{}, {CLAUDE_CONFIG_DIR:configDir});
  await f.request('PUT','/v1/config',profile);
  const id = await f.create('cli','Keep title');
  await f.executor.terminal(id);
  const root = f.store.get(id).claudeSessionId!;
  const dir = transcriptDir(configDir,f.cwd);
  await mkdir(dir,{recursive:true});
  const user = (content:string) => line({type:'user',uuid:randomUUID(),message:{content}});
  await writeFile(join(dir,root+'.jsonl'),user('/clear')+user('first'));
  const started = f.store.get(id).transcriptStarted!;
  const history = [];
  let previous = root;
  for (const [index,text] of ['second','third','','other'].entries()) {
    const sessionId = randomUUID(), parentUuid = randomUUID(), time = started + 100*index;
    const origin = text === 'other' ? randomUUID() : root;
    history.push(line({display:'/clear',sessionId:text==='other'?origin:previous,timestamp:time,project:f.cwd}));
    const receipt = {type:'system',subtype:'local_command',commandRun:{command:'clear'},content:'<local-command-stdout></local-command-stdout>',
      sessionId,parentUuid,cwd:f.cwd,timestamp:new Date(time).toISOString(),uuid:randomUUID()};
    await writeFile(join(dir,sessionId+'.jsonl'),
      line({type:'user',uuid:parentUuid,message:{content:'<command-name>/clear</command-name>'}})+line(receipt)+
      (text ? user(text)+line({type:'assistant',session_id:origin,sessionId,uuid:randomUUID(),message:{content:'answer'}}) : ''));
    if (text!=='other') previous = sessionId;
  }
  await writeFile(join(configDir,'history.jsonl'),history.join(''));
  await f.executor.switchMode(id,'desktop');
  assert.equal(f.store.get(id).claudeSessionId,previous);
  assert.equal(f.store.get(id).title,'Keep title');
  const imported = () => f.store.replay(id).events.filter(e=>e.payload.source==='cli').map(e=>e.payload.text ?? e.type);
  const expected = ['/clear','first','context_cleared','second','answer','context_cleared','third','answer','context_cleared'];
  assert.deepEqual(imported(),expected);
  f.store.update(id,{claudeSessionId:root,transcriptStarted:started,transcriptOffset:0});
  await f.executor.startMessage(id,'next');
  assert.deepEqual(imported(),expected);
  assert.equal(f.queries[0]!.options.resume,previous);
  f.queries[0]!.query.end();
});

test('desktop commands validate mode, confirmation, session scope and SDK availability',async t=>{
  const f=await fixture(t);
  await f.request('PUT','/v1/config',profile);
  const id=await f.create(), other=await f.create();
  const url='/v1/sessions/'+id+'/commands';
  const run=(text:string,confirmed=false)=>f.request('POST',url,{text,confirmed});
  assert.equal((await run('/help')).json().commands.length,4);
  for (const text of ['/rename','/clear','/help x','/unknown','/compact']) assert.equal((await run(text)).statusCode,400);
  assert.equal(f.queries.length,0);
  assert.equal(f.store.get(id).title,'');
  await run('/rename Two  words');
  await run('/model alternate');
  assert.equal(f.store.get(id).model,'alternate');
  assert.equal(f.store.get(id).title,'Two  words');
  assert.equal(f.store.get(other).model,profile.model);
  await f.executor.startMessage(id,'hello');
  const q=f.queries[0]!.query;
  q.push({type:'system',subtype:'init',session_id:randomUUID(),slash_commands:['compact','color'],terminal_slash_commands:['color']});
  assert.equal((await run('/clear',true)).statusCode,409);
  q.end(); await until(()=>f.store.get(id).status==='idle');
  assert.equal((await run('/color')).json().error.code,'CLI_ONLY');
  assert.equal(f.executor.commands(other).length,4);
  assert.equal((await run('/compact keep  names')).statusCode,200);
  const compact=f.queries[1]!.query;
  compact.push({type:'system',subtype:'local_command_output',content:'done'});
  compact.push({type:'result',result:'done'});
  compact.end(); await until(()=>f.store.get(id).status==='idle');
  assert.ok(f.store.replay(id).events.some(e=>e.type==='command_output' && e.payload.text==='done'));
  assert.equal((await run('/clear',true)).statusCode,200);
  assert.equal(f.store.get(id).claudeSessionId,undefined);
  assert.equal(f.store.replay(id).events.filter(e=>e.type==='context_cleared').length,1);
  await f.executor.switchMode(id,'cli');
  assert.equal((await run('/clear',true)).statusCode,409);
  await f.executor.terminal(id);
  assert.equal(f.spawns[0]!.args[0],'--session-id');
});
