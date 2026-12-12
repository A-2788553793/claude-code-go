import test, {type TestContext} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp, mkdir, writeFile, readFile, symlink, rm, appendFile, stat, readdir, chmod} from 'node:fs/promises';
import {join, resolve} from 'node:path';
import {randomUUID} from 'node:crypto';
import {setImmediate as tick} from 'node:timers/promises';
import type {Options, PermissionResult} from '@anthropic-ai/claude-agent-sdk';
import {createBridge, type BridgeOptions} from '../src/server.js';
import {SessionStore} from '../src/store.js';
import {Redactor} from '../src/security.js';
import {ConfigManager} from '../src/config.js';
import type {SdkQuery, PtyProcess, PtySpawnOptions} from '../src/adapters.js';

const token = 'test-bridge-token-0000000000';
const headers = {authorization: 'Bearer ' + token};
const profile = {localForward:false, baseUrl: 'https://relay.example.test', authType: 'api-key' as const, model: 'fixture-model', credential: 'super-secret-credential', permissionMode: 'default' as const};
class MockQuery implements SdkQuery {
  private values: unknown[] = []; private wake?: () => void; private ended = false;
  modes: string[] = []; models: string[] = [];
  async setModel(model:string){this.models.push(model);}
  async setPermissionMode(mode:string){this.modes.push(mode);}
  interrupts = 0; closes = 0; ignoreClose = false;
  push(value: unknown) {this.values.push(value); this.wake?.();}
  end() {this.ended = true; this.wake?.();}
  async *[Symbol.asyncIterator]() {while (!this.ended || this.values.length) {if (this.values.length) yield this.values.shift(); else await new Promise<void>(r => {this.wake = r;});}}
  async interrupt() {this.interrupts++;}
  close() {this.closes++; if (!this.ignoreClose) this.end();}
}
class MockPty implements PtyProcess {
  inputs: string[] = []; sizes: number[][] = []; kills: string[] = [];
  private data = new Set<(data: string) => void>(); private exits = new Set<(e: {exitCode: number}) => void>();
  write(data: string) {this.inputs.push(data);} resize(cols: number, rows: number) {this.sizes.push([cols, rows]);}
  kill(signal = 'SIGTERM') {this.kills.push(signal); queueMicrotask(() => this.exit(0));}
  onData(fn: (data: string) => void) {this.data.add(fn); return {dispose: () => {this.data.delete(fn);}};}
  onExit(fn: (e: {exitCode: number}) => void) {this.exits.add(fn); return {dispose: () => {this.exits.delete(fn);}};}
  output(data: string) {for (const fn of this.data) fn(data);} exit(exitCode: number) {for (const fn of this.exits) fn({exitCode});}
}
async function until(predicate: () => boolean) {const end = Date.now() + 3000; while (Date.now() < end) {if (predicate()) return; await new Promise(r => setTimeout(r, 2));} assert.fail('Condition did not settle');}
async function fixture(t: TestContext, extra: Partial<BridgeOptions> = {}) {
  const dir = await mkdtemp(resolve('.test-state-'));
  const cwd = join(dir, 'workspace'); await mkdir(cwd);
  const queries: {query: MockQuery; options: Options; prompt: string}[] = [];
  const spawns: {file: string; args: string[]; options: PtySpawnOptions; pty: MockPty}[] = [];
  const bridge = await createBridge({token, stateDir: join(dir, 'state'), workspaceRoot: cwd,
    env: {PATH: process.env.PATH, HOME: dir, ANTHROPIC_AUTH_TOKEN: 'stale-bearer', ANTHROPIC_API_KEY: 'stale-key', ANTHROPIC_CUSTOM_HEADERS: 'stale-header', CLAUDE_CODE_USE_BEDROCK: '1', BRIDGE_TOKEN: token, PHONE_RPC_TOKEN: 'phone-secret-fixture', PHONE_RPC_URL: 'http://127.0.0.1:8766/rpc'},
    queryFactory: ({options, prompt}) => {const query = new MockQuery(); queries.push({query, options, prompt}); return query;},
    ptyFactory: (file, args, options) => {const pty = new MockPty(); spawns.push({file, args, options, pty}); return pty;}, ...extra});
  await bridge.app.ready();
  t.after(async () => {await bridge.app.close(); assert.ok(dir.startsWith(resolve('.test-state-'))); await rm(dir, {recursive: true, force: true});});
  const request = (method: 'GET'|'POST'|'PUT'|'PATCH', url: string, payload?: object) => bridge.app.inject({method, url, headers, ...(payload ? {payload} : {})});
  const create = async (mode: 'desktop'|'cli' = 'desktop') => {const response = await request('POST', '/v1/sessions', {cwd, mode}); assert.equal(response.statusCode, 201, response.body); return response.json().id as string;};
  const configured = await request('PUT', '/v1/config', profile);
  assert.equal(configured.statusCode, 200, configured.body);
  return {...bridge, dir, cwd, queries, spawns, request, create};
}

test('HTTP authentication, origin enforcement and strict validation', async t => {
  const f = await fixture(t);
  assert.equal((await f.app.inject('/v1/health')).statusCode, 401);
  assert.equal((await f.app.inject({url: '/v1/health', headers: {authorization: 'Bearer wrong'}})).statusCode, 401);
  assert.equal((await f.app.inject({url: '/v1/health', headers: {...headers, origin: 'https://evil.test'}})).statusCode, 403);
  assert.equal((await f.app.inject({url: '/v1/health', headers: {...headers, origin: 'http://localhost:3000'}})).statusCode, 200);
  assert.equal((await f.request('POST', '/v1/sessions', {cwd: f.cwd, mode: 'bypass'})).statusCode, 400);
  assert.equal((await f.request('PUT', '/v1/config', {...profile, permissionMode: 'dontAsk'})).statusCode, 400);
  assert.equal((await f.request('PUT', '/v1/config', {...profile, baseUrl: 'https://user:password@relay.test'})).statusCode, 400);
  assert.equal((await f.request('GET', '/v1/sessions/not-a-uuid')).statusCode, 400);
  assert.equal((await f.request('GET', '/v1/sessions/' + randomUUID())).statusCode, 404);
});

test('profile persists settings only and exactly one credential enters sanitized child env', async t => {
  const f = await fixture(t); const id = await f.create();
  const publicProfile = (await f.request('GET', '/v1/config')).body;
  assert.ok(!publicProfile.includes(profile.credential)); assert.ok(!publicProfile.includes('credential'));
  const saved = await readFile(join(f.dir, 'state', 'profile.json'), 'utf8'); assert.ok(!saved.includes(profile.credential));
  const env = f.config.executionEnv(); assert.equal(env.ANTHROPIC_API_KEY, profile.credential);
  for (const key of ['ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_CUSTOM_HEADERS', 'CLAUDE_CODE_USE_BEDROCK', 'BRIDGE_TOKEN']) { assert.equal(env[key], undefined); assert.equal(f.config.sdkEnv()[key], undefined); }
  await f.request('PUT', '/v1/config', {...profile, authType: 'bearer', credential: 'new-bearer'});
  const bearer = f.config.executionEnv(); assert.equal(bearer.ANTHROPIC_AUTH_TOKEN, 'new-bearer'); assert.equal(bearer.ANTHROPIC_API_KEY, undefined);
  f.store.append(id, 'error', {message: 'super-secret-credential new-bearer phone-secret-fixture Bearer token-data', apiKey: 'arbitrary'});
  const events = JSON.stringify(f.store.replay(id));
  for (const secret of [profile.credential, 'new-bearer', 'phone-secret-fixture', 'token-data', 'arbitrary']) assert.ok(!events.includes(secret));
});

test('profile replacement is private, durable and ignores legacy temporary symlinks', async t => {
  const f = await fixture(t);
  const path = join(f.dir, 'state', 'profile.json');
  const untouched = join(f.cwd, 'untouched');
  await writeFile(untouched, 'not configuration');
  await symlink(untouched, path + '.tmp');
  await chmod(path, 0o777);
  assert.equal((await stat(path)).mode & 0o777, 0o777);
  const response = await f.request('PUT', '/v1/config', {...profile, model: 'atomic-model'});
  assert.equal(response.statusCode, 200, response.body);
  assert.equal((await stat(path)).mode & 0o777, 0o600);
  const saved = await readFile(path, 'utf8');
  assert.equal(JSON.parse(saved).model, 'atomic-model');
  assert.ok(!saved.includes(profile.credential));
  assert.equal(await readFile(untouched, 'utf8'), 'not configuration');
  assert.deepEqual((await readdir(join(f.dir, 'state'))).filter(name => name.startsWith('profile.json.')), ['profile.json.tmp']);
});

test('failed profile persistence preserves credentials and removes temporary files', async t => {
  const f = await fixture(t);
  const path = join(f.dir, 'state', 'profile.json');
  const before = f.config.publicProfile();
  await rm(path); await mkdir(path);
  const response = await f.request('PUT', '/v1/config', {...profile, model: 'must-not-apply', credential: 'never-persist-this-credential'});
  assert.equal(response.statusCode, 500, response.body);
  assert.equal(response.json().error.code, 'CONFIG_WRITE_FAILED');
  assert.match(response.json().error.message, /\(E[A-Z0-9_]+\)/);
  assert.ok(!response.body.includes(f.dir));
  assert.ok(!response.body.includes('never-persist-this-credential'));
  assert.deepEqual(f.config.publicProfile(), before);
  assert.equal(f.config.executionEnv().ANTHROPIC_API_KEY, profile.credential);
  assert.deepEqual((await readdir(join(f.dir, 'state'))).filter(name => name.startsWith('profile.json.')), []);
});

test('managed native CLI default survives model updates and legacy profile reloads', async t => {
  const executable = '/opt/claude/bin/claude';
  const f = await fixture(t, {env: {PATH: process.env.PATH, CLAUDE_EXECUTABLE: executable}});
  assert.equal(f.config.publicProfile().claudeExecutable, executable);
  await f.request('PUT', '/v1/config', {...profile, model: 'updated-model'});
  assert.equal(f.config.publicProfile().claudeExecutable, executable);
  const id = await f.create();
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'native CLI fixture'})).statusCode, 200);
  assert.equal(f.queries[0]?.options.pathToClaudeCodeExecutable, executable);
  f.queries[0]!.query.end();
  await f.request('PUT', '/v1/config', {...profile, claudeExecutable: '/custom/claude'});
  assert.equal(f.config.publicProfile().claudeExecutable, '/custom/claude');
  const {credential: _credential, ...legacy} = profile;
  await writeFile(join(f.dir, 'state', 'profile.json'), JSON.stringify(legacy));
  const restored = new ConfigManager(join(f.dir, 'state'), new Redactor(), {CLAUDE_EXECUTABLE: executable});
  assert.equal(restored.publicProfile().claudeExecutable, executable);
  assert.throws(() => restored.executionEnv(), /Submit profile credentials/);
  assert.ok(!JSON.stringify(restored.publicProfile()).includes(profile.credential));
});

test('files enforce traversal, symlink containment, workspace root, size and binary limits', async t => {
  const f = await fixture(t); const id = await f.create();
  await writeFile(join(f.cwd, 'hello.txt'), 'hello'); await writeFile(join(f.dir, 'outside.txt'), 'outside');
  await symlink(join(f.dir, 'outside.txt'), join(f.cwd, 'escape'));
  await symlink(join(f.cwd, 'hello.txt'), join(f.cwd, 'inside'));
  const get = (path: string) => f.request('GET', '/v1/files?sessionId=' + id + '&path=' + encodeURIComponent(path));
  assert.equal((await get('hello.txt')).json().content, 'hello');
  assert.equal((await get('inside')).json().content, 'hello');
  for (const path of ['../outside.txt', '/etc/passwd', 'escape', 'a/../../outside.txt']) assert.equal((await get(path)).statusCode, 403);
  assert.ok(!(await get('')).body.includes('escape'));
  await writeFile(join(f.cwd, 'binary'), Buffer.from([1,0,2])); assert.equal((await get('binary')).statusCode, 415);
  await writeFile(join(f.cwd, 'large'), 'a'.repeat(512 * 1024 + 1)); assert.equal((await get('large')).statusCode, 413);
  assert.equal((await f.request('POST', '/v1/sessions', {cwd: f.dir, mode: 'desktop'})).statusCode, 403);
});

test('durable events maintain sequence, compaction gap and crash recovery', async t => {
  const dir = await mkdtemp(resolve('.test-state-')); const redactor = new Redactor(['fixture-secret']);
  t.after(async () => {assert.ok(dir.startsWith(resolve('.test-state-'))); await rm(dir, {recursive: true, force: true});});
  let store = new SessionStore(dir, redactor, 4); const s = store.create(dir, 'desktop');
  assert.throws(() => new SessionStore(dir, redactor), /Another bridge/);
  for (let i = 0; i < 8; i++) store.append(s.id, 'text_delta', {text: 'fixture-secret ' + i});
  const previous = store.replay(s.id); assert.equal(previous.events.length, 4); assert.equal(previous.truncated, true);
  assert.equal(previous.latestSeq, 9); store.update(s.id, {status: 'running'}); const seq = store.replay(s.id).latestSeq; store.close();
  await appendFile(join(dir, 'events', s.id + '.jsonl'), '{partial');
  store = new SessionStore(dir, redactor, 4);
  assert.equal(store.get(s.id).status, 'error');
  const recovery = store.replay(s.id, seq);
  assert.equal(recovery.latestSeq, seq + 1);
  assert.deepEqual(recovery.events.map(({type, payload}) => ({type, payload})), [
    {type: 'status', payload: {status: 'error'}},
  ]);
  const event = store.append(s.id, 'system', {message: 'next'}); assert.equal(store.replay(s.id, event.seq - 1).events[0].seq, event.seq);
  assert.ok(!(await readFile(join(dir, 'events', s.id + '.jsonl'), 'utf8')).includes('fixture-secret'));
  store.close();
});

test('SDK stream mapping, approvals allow/deny, interrupt and captured session id', async t => {
  const f = await fixture(t); const id = await f.create();
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'hello'})).statusCode, 200);
  const {query, options} = f.queries[0], claudeId = randomUUID();
  query.push({type: 'system', subtype: 'init', session_id: claudeId});
  query.push({type: 'stream_event', event: {type: 'content_block_delta', delta: {type: 'text_delta', text: 'hello'}}});
  query.push({type: 'assistant', message: {content: [{type: 'text', text: 'hello'}, {type: 'tool_use', id: 'tool1', name: 'Bash', input: {command: 'pwd'}}]}});
  query.push({type: 'user', message: {content: [{type: 'tool_result', tool_use_id: 'tool1', content: 'result'}]}});
  await until(() => f.store.get(id).claudeSessionId === claudeId);
  let approval = options.canUseTool!('Bash', {command: 'pwd'}, {signal: new AbortController().signal, requestId: randomUUID(), toolUseID: 'tool1'});
  let request = f.store.replay(id).events.filter(e => e.type === 'approval_request').at(-1)!;
  const requestId = request.payload.requestId as string;
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/approvals', {requestId, allow: true, updatedInput: {command: 'echo yes'}})).statusCode, 200);
  const allowed = await approval; assert.deepEqual(allowed, {behavior: 'allow', updatedInput: {command: 'echo yes'}});
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/approvals', {requestId, allow: true})).statusCode, 404);
  approval = options.canUseTool!('Bash', {command: 'pwd'}, {signal: new AbortController().signal, requestId: randomUUID(), toolUseID: 'tool2'});
  request = f.store.replay(id).events.filter(e => e.type === 'approval_request').at(-1)!;
  f.executor.approve(id, request.payload.requestId as string, false); assert.equal((await approval)?.behavior, 'deny');
  const pending = options.canUseTool!('Bash', {}, {signal: new AbortController().signal, requestId: randomUUID(), toolUseID: 'tool3'});
  assert.equal((await f.request('POST', '/v1/sessions/' + id + '/messages', {text: 'overlap'})).statusCode, 409);
  await f.executor.interrupt(id); assert.equal((await pending)?.behavior, 'deny'); assert.equal(query.interrupts, 1); assert.equal(f.store.get(id).status, 'idle');
  const types = f.store.replay(id).events.map(e => e.type);
  for (const type of ['user_message', 'text_delta', 'assistant_message', 'tool_start', 'tool_result', 'approval_request']) assert.ok(types.includes(type), type);
  assert.equal(f.store.replay(id).events.filter(e => e.type === 'user_message').length, 1);
  assert.ok(types.indexOf('assistant_message') < types.indexOf('tool_start'));
  assert.equal(options.mcpServers?.phone.type, 'stdio'); assert.ok(f.config.mcpPath.replace(/\\/g, '/').endsWith('/packages/phone-mcp/dist/index.js'));
});

test('user messages survive a bridge restart with assistant history', async t => {
  const f = await fixture(t); const id = await f.create(); await f.executor.startMessage(id, 'persist this question');
  f.queries[0].query.push({type: 'assistant', message: {content: [{type: 'text', text: 'persist this answer'}]}});
  f.queries[0].query.end(); await until(() => f.store.get(id).status === 'idle'); await f.app.close();
  const reloaded = new SessionStore(join(f.dir, 'state'), f.redactor);
  try {
    const events = reloaded.replay(id).events;
    assert.deepEqual(events.filter(e => e.type === 'user_message').map(e => e.payload.text), ['persist this question']);
    assert.deepEqual(events.filter(e => e.type === 'assistant_message').map(e => e.payload.text), ['persist this answer']);
  } finally {reloaded.close();}
});

test('single executor handoff desktop to CLI and back resumes same UUID; new CLI allocates id', async t => {
  const f = await fixture(t); const id = await f.create(); await f.executor.startMessage(id, 'hello');
  const claudeId = randomUUID(); f.queries[0].query.push({type: 'system', subtype: 'init', session_id: claudeId});
  await until(() => f.store.get(id).claudeSessionId === claudeId);
  await f.executor.switchMode(id, 'cli'); const pty = await f.executor.terminal(id);
  assert.equal(await f.executor.terminal(id), pty); assert.equal(f.spawns.length, 1);
  assert.deepEqual(f.spawns[0].args.slice(0, 2), ['--resume', claudeId]);
  assert.ok(!f.spawns[0].args.join(' ').includes('phone-secret-fixture'));
  assert.ok(f.spawns[0].args.join(' ').includes('$' + '{PHONE_RPC_TOKEN}'));
  assert.equal(f.spawns[0].options.env.PHONE_RPC_TOKEN, 'phone-secret-fixture');
  await assert.rejects(f.executor.startMessage(id, 'overlap'), /executor/);
  await f.executor.switchMode(id, 'desktop'); assert.ok(f.spawns[0].pty.kills.includes('SIGTERM'));
  await f.executor.startMessage(id, 'resume'); assert.equal(f.queries[1].options.resume, claudeId); await f.executor.interrupt(id);
  const fresh = await f.create('cli'); await f.executor.terminal(fresh);
  assert.equal(f.spawns[1].args[0], '--session-id'); assert.equal(f.spawns[1].args[1], f.store.get(fresh).claudeSessionId);
  await f.executor.interrupt(fresh);
});

test('WebSocket auth, replay, live sequence and PTY reconnect without duplicate process or input', async t => {
  const f = await fixture(t); const id = await f.create(); f.store.append(id, 'text_delta', {text: 'before'});
  await assert.rejects(f.app.injectWS('/v1/events?sessionId=' + id), /401/);
  await assert.rejects(f.app.injectWS('/v1/events?sessionId=' + id, {headers: {...headers, origin: 'https://evil.test'}}), /403/);
  const events: {seq: number}[] = [];
  const ws = await f.app.injectWS('/v1/events?sessionId=' + id + '&after=1', {headers}, {onInit: ws => ws.on('message', raw => events.push(JSON.parse(raw.toString())))});
  await until(() => events.length === 1); assert.equal(events[0].seq, 2);
  f.store.append(id, 'text_delta', {text: 'after'}); await until(() => events.length === 2); assert.equal(events[1].seq, 3); ws.close();
  const cli = await f.create('cli'); const terminal = '/v1/sessions/' + cli + '/terminal';
  const first = await f.app.injectWS(terminal, {headers}); await until(() => f.spawns.length === 1); await tick();
  first.send(JSON.stringify({type: 'input', data: 'pwd\r'})); await until(() => f.spawns[0].pty.inputs.length === 1);
  first.send(JSON.stringify({type: 'resize', cols: 100, rows: 30})); await until(() => f.spawns[0].pty.sizes.length === 1);
  f.spawns[0].pty.output('\x1b[?1049hterminal fixture'); await new Promise(r => setTimeout(r,40)); first.close(); await tick();
  const output: {type: string; data?: string}[] = [];
  const second = await f.app.injectWS(terminal, {headers}, {onInit: ws => ws.on('message', raw => output.push(JSON.parse(raw.toString())))});
  await until(() => output.some(e => e.data === '\x1b[?1049hterminal fixture'));
  assert.equal(f.spawns.length, 1); assert.deepEqual(f.spawns[0].pty.inputs, ['pwd\r']);
  await f.executor.interrupt(cli); second.close();
});

test('SDK error result preserves allocated CLI id and surfaces actionable recovery', async t => {
  const f = await fixture(t); const id = await f.create('cli'); await f.executor.terminal(id); await f.executor.switchMode(id, 'desktop');
  const claudeId = f.store.get(id).claudeSessionId; await f.executor.startMessage(id, 'first desktop turn');
  // The CLI never saved a turn, so the desktop turn creates the transcript under the allocated ID.
  assert.equal(f.queries[0].options.resume, undefined); assert.equal(f.queries[0].options.sessionId, claudeId);
  f.queries[0].query.push({type: 'result', is_error: true, errors: ['Session ID already in use']}); f.queries[0].query.end();
  await until(() => f.store.get(id).status === 'error');
  assert.equal(f.store.get(id).claudeSessionId, claudeId);
  assert.ok(JSON.stringify(f.store.replay(id)).includes('only allocated its ID'));
  // The conflict proves the transcript exists, so the next turn resumes it.
  assert.equal(f.store.get(id).claudeSessionConfirmed, true);
  await f.executor.startMessage(id, 'retry'); assert.equal(f.queries[1].options.resume, claudeId); await f.executor.interrupt(id);
});

test('AskUserQuestion complete input and updated answer roundtrip reaches SDK', async t => {
  const f = await fixture(t); const id = await f.create(); await f.executor.startMessage(id, 'question');
  const input = {questions: [{question: 'Choose path?', header: 'Path', options: [{label: 'A', description: 'a'}], multiSelect: false}]};
  const waiting = f.queries[0].options.canUseTool!('AskUserQuestion', input, {signal: new AbortController().signal, toolUseID: 'ask1', requestId: randomUUID()});
  const request = f.store.replay(id).events.find(e => e.type === 'approval_request')!;
  assert.deepEqual(request.payload.input, input);
  const updatedInput = {...input, answers: {'Choose path?': 'A'}};
  f.executor.approve(id, request.payload.requestId as string, true, updatedInput);
  assert.deepEqual(await waiting, {behavior: 'allow', updatedInput}); await f.executor.interrupt(id);
});

test('stop timeout preserves lease and mode until executor actually confirms completion', async t => {
  const f = await fixture(t, {stopTimeoutMs: 30}); const id = await f.create(); await f.executor.startMessage(id, 'hang');
  f.queries[0].query.ignoreClose = true;
  await assert.rejects(f.executor.switchMode(id, 'cli'), /lease retained/); assert.equal(f.store.get(id).mode, 'desktop');
  await assert.rejects(f.executor.startMessage(id, 'overlap'), /executor/);
  f.queries[0].query.end(); await until(() => f.store.get(id).status === 'idle');
  await f.executor.switchMode(id, 'cli'); assert.equal(f.store.get(id).mode, 'cli');
});

test('SDK status, thinking correction and redaction survive replay without system noise', async t => {
  const f=await fixture(t), id=await f.create();
  await f.executor.startMessage(id,'show progress');
  const {query,options}=f.queries[0]!;
  options.stderr?.('diagnostic ' + profile.credential);
  query.push({type:'system',subtype:'init'});
  query.push({type:'system',subtype:'status',status:'compacting'});
  for (const event of [
    {type:'content_block_start',content_block:{type:'thinking'}},
    {type:'content_block_delta',delta:{type:'thinking_delta',thinking:'draft'}},
    {type:'content_block_stop'}
  ]) query.push({type:'stream_event',event});
  query.push({type:'assistant',message:{content:[{type:'thinking',thinking:'final'},{type:'redacted_thinking',data:'hidden bytes'}]}});
  query.push({type:'result',is_error:true,result:'API Error: 401'});
  query.end();
  await until(()=>f.store.get(id).status==='error');
  const events=f.store.replay(id).events;
  assert.ok(!events.some(e=>e.type==='system'));
  assert.equal(events.find(e=>e.type==='activity')?.payload.status,'compacting');
  assert.equal(events.filter(e=>e.type==='thinking_start').length,2);
  assert.equal(events.find(e=>e.payload.text==='final')?.payload.key,events.find(e=>e.payload.text==='draft')?.payload.key);
  assert.ok(!JSON.stringify(events).includes('hidden bytes'));
  assert.ok(!JSON.stringify(events).includes(profile.credential));
  assert.match(JSON.stringify(events),/HTTP_401/);
});

test('session overrides, live edits, plan approval and protected phone actions',async t=>{
  const f=await fixture(t), id=await f.create(), other=await f.create();
  const path='/v1/sessions/'+id;
  const patch=async(body:object)=>assert.equal((await f.request('PATCH',path,body)).statusCode,200);
  await patch({model:'new',permissionMode:'plan'});
  assert.equal(f.store.get(other).model,profile.model);
  await f.executor.startMessage(id,'start');
  const {options,query}=f.queries[0]!;
  assert.equal(options.env?.ANTHROPIC_DEFAULT_OPUS_MODEL,'new');
  const ask=(name:string)=>options.canUseTool!(name,{}, {signal:new AbortController().signal,requestId:randomUUID(),toolUseID:name});
  const requestId=()=>f.store.replay(id).events.filter(e=>e.type==='approval_request').at(-1)!.payload.requestId as string;
  const plan=ask('ExitPlanMode');
  await f.executor.answer(id,requestId(),true,undefined,'default');
  assert.equal((await plan)?.behavior,'allow');
  assert.equal(query.modes.at(-1),'default');
  const pending=ask('Edit');
  await patch({permissionMode:'acceptEdits',model:'next'});
  assert.equal((await pending)?.behavior,'allow');
  assert.equal(query.models.at(-1),'next');
  assert.equal(f.store.get(id).previousModel,'new');
  await patch({permissionMode:'bypassPermissions'});
  assert.equal(query.modes.at(-1),'default');
  assert.equal((await ask('Bash'))?.behavior,'allow');
  const phone=ask('mcp__phone__tap');
  f.executor.approve(id,requestId(),false);
  assert.equal((await phone)?.behavior,'deny');
  query.end();
});

test('CLI answers split DA, drops duplicate replies and ignores shutdown prose',async t=>{
  const f=await fixture(t), id=await f.create('cli'), handle=await f.executor.terminal(id);
  const pty=f.spawns[0]!.pty;
  pty.output('startup\x1b[');pty.output('0c');
  handle.write('\x1b[?1;2c');
  assert.deepEqual(pty.inputs,['\x1b[?1;2c']);
  pty.output('\x1b[?10');pty.output('49hscreen');
  assert.equal(f.executor.terminalState(id).ready,true);
  const switching=f.executor.switchMode(id,'desktop');
  assert.equal(pty.inputs.at(-1),'\x03');
  pty.output('Resume this session');pty.exit(0);
  await switching;
  assert.deepEqual(pty.kills,[]);
  const output=f.store.replay(id).events.filter(e=>e.type==='terminal_output');
  assert.deepEqual(output.map(e=>e.payload.data),['\x1b[?1049hscreen']);
});

test('classic terminal fallback and stuck process escalation',async t=>{
  const f=await fixture(t), id=await f.create('cli');
  await f.executor.terminal(id);
  const pty=f.spawns[0]!.pty;
  await new Promise(r=>setTimeout(r,5050));
  assert.equal(f.executor.terminalState(id).ready,true);
  pty.kill=signal=>{pty.kills.push(signal!);if(signal==='SIGKILL')pty.exit(0);};
  await f.executor.switchMode(id,'desktop');
  assert.deepEqual(pty.kills,['SIGTERM','SIGKILL']);
});

test('legacy sessions inherit profile defaults once and retain independent overrides',async t=>{
  const f=await fixture(t);
  const id=await f.create();
  const dir=join(f.dir,'state');
  await f.app.close();
  const index=join(dir,'sessions.json');
  const sessions=JSON.parse(await readFile(index,'utf8'));
  delete sessions[0].permissionMode;
  delete sessions[0].model;
  await writeFile(index,JSON.stringify(sessions));
  const restored=await createBridge({token,stateDir:dir});
  try{
    assert.equal(restored.store.get(id).model,profile.model);
    assert.equal(restored.store.get(id).permissionMode,'default');
    restored.config.update({...profile,model:'future',permissionMode:'plan'});
    assert.equal(restored.store.create(f.cwd,'desktop').model,'future');
    assert.equal(restored.store.get(id).model,profile.model);
  }finally{await restored.app.close();}
});

test('reconnect replay starts after latest terminal_start and excludes previous exit',async t=>{
  const f=await fixture(t),id=await f.create('cli');
  await f.executor.terminal(id);
  f.spawns[0]!.pty.output('\x1b[?1049hold');
  f.spawns[0]!.pty.exit(0);
  await f.executor.terminal(id);
  f.spawns[1]!.pty.output('\x1b[?1049hnew');
  const frames:string[]=[];
  const socket=await f.app.injectWS('/v1/sessions/'+id+'/terminal',{headers},{onInit:ws=>ws.on('message',raw=>frames.push(raw.toString()))});
  await until(()=>frames.some(value=>value.includes('ready')));
  assert.ok(frames.some(value=>value.includes('new')));
  assert.ok(!frames.some(value=>value.includes('old')));
  socket.close();
});

test('assembled thinking arriving before content_block_stop corrects the active block',async t=>{
  const f=await fixture(t),id=await f.create();
  await f.executor.startMessage(id,'hi');
  const {query}=f.queries[0]!;
  query.push({type:'stream_event',event:{type:'content_block_start',index:0,content_block:{type:'thinking'}}});
  query.push({type:'stream_event',event:{type:'content_block_delta',index:0,delta:{type:'thinking_delta',thinking:'draft'}}});
  query.push({type:'assistant',message:{content:[{type:'thinking',thinking:'final'}]}});
  query.push({type:'stream_event',event:{type:'content_block_stop',index:0}});
  query.end();
  await until(()=>f.store.get(id).status==='idle');
  const thoughts=f.store.replay(id).events.filter(e=>e.type.startsWith('thinking_'));
  assert.deepEqual(thoughts.map(e=>e.type),['thinking_start','thinking_delta','thinking_end']);
  assert.equal(new Set(thoughts.map(e=>e.payload.key)).size,1);
  assert.equal(thoughts.at(-1)?.payload.text,'final');
  assert.equal(f.redactor.text('task-id'),'task-id');
});
