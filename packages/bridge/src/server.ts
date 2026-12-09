import Fastify from 'fastify';
import websocket from '@fastify/websocket';
import type { WebSocket } from 'ws';
import { existsSync } from 'node:fs';
import { resolve } from 'node:path';
import { z } from 'zod';
import { authenticated, checkOrigin, Redactor } from './security.js';
import { ConfigManager, configInputSchema } from './config.js';
import { Executor } from './executor.js';
import { SessionStore } from './store.js';
import { BridgeError, uuid, modeSchema, type BridgeEvent } from './types.js';
import { workspace, readWorkspaceFile } from './files.js';
import { loadPty, type QueryFactory, type PtyFactory } from './adapters.js';

const idSchema = z.object({id: uuid});
const afterSchema = z.coerce.number().int().min(0).max(Number.MAX_SAFE_INTEGER).default(0);
const replayQuery = z.object({sessionId: uuid, after: afterSchema});
const terminalInput = z.discriminatedUnion('type', [
  z.object({type: z.literal('input'), data: z.string().max(65536)}).strict(),
  z.object({type: z.literal('resize'), cols: z.number().int().min(2).max(500), rows: z.number().int().min(1).max(300)}).strict(),
]);
export interface BridgeOptions {
  token: string; stateDir: string; workspaceRoot?: string; env?: NodeJS.ProcessEnv;
  mcpPath?: string; queryFactory?: QueryFactory; ptyFactory?: PtyFactory;
  maxEvents?: number; stopTimeoutMs?: number;
}
function send(socket: WebSocket, value: unknown): void {
  if (socket.readyState !== 1) return;
  if (socket.bufferedAmount > 2 * 1024 * 1024) { socket.close(1013, 'Reconnect to replay events'); return; }
  socket.send(JSON.stringify(value));
}
export async function createBridge(options: BridgeOptions) {
  if (!options.token || options.token.length < 16) throw new Error('BRIDGE_TOKEN must contain at least 16 characters');
  const env = options.env ?? process.env;
  const redactor = new Redactor([options.token, env.PHONE_RPC_TOKEN]);
  const store = new SessionStore(resolve(options.stateDir), redactor, options.maxEvents);
  let config: ConfigManager;
  try { config = new ConfigManager(resolve(options.stateDir), redactor, env, options.mcpPath); }
  catch (error) {store.close(); throw error;}
  let ptyFactory = options.ptyFactory;
  if (!ptyFactory) { try { ptyFactory = await loadPty(); } catch { /* optional native module */ } }
  const executor = new Executor(store, config, options.queryFactory, ptyFactory, options.stopTimeoutMs);
  const app = Fastify({logger: false, bodyLimit: 1024 * 1024, requestTimeout: 15000, connectionTimeout: 15000});
  await app.register(websocket, {options: {maxPayload: 128 * 1024}});
  app.addHook('onRequest', async (request, reply) => {
    if (!authenticated(request.headers.authorization, options.token)) throw new BridgeError('AUTH_REQUIRED', 'Valid Bearer token required', 401);
    checkOrigin(request.headers.origin);
    reply.header('Cache-Control', 'no-store'); reply.header('X-Content-Type-Options', 'nosniff');
  });
  app.setErrorHandler((error, _request, reply) => {
    if (error instanceof z.ZodError) return reply.code(400).send({error: {code: 'VALIDATION_ERROR', message: 'Request failed schema validation'}});
    if (error instanceof BridgeError) return reply.code(error.statusCode).send({error: {code: error.code, message: redactor.text(error.message)}});
    const err = error as {code?: string; statusCode?: number};
    if (err.code === 'ENOENT') return reply.code(404).send({error: {code: 'NOT_FOUND', message: 'Path does not exist'}});
    const statusCode = err.statusCode && err.statusCode >= 400 && err.statusCode < 500 ? err.statusCode : 500;
    return reply.code(statusCode).send({error: {code: statusCode === 500 ? 'INTERNAL_ERROR' : 'BAD_REQUEST', message: statusCode === 500 ? 'Bridge operation failed' : 'Invalid request'}});
  });
  app.get('/v1/health', async () => ({ok: true, version: '0.1.0', capabilities: {desktop: true, cli: !!ptyFactory, phone: !!env.PHONE_RPC_TOKEN && existsSync(config.mcpPath)}}));
  app.get('/v1/config', async () => config.publicProfile());
  app.put('/v1/config', async request => config.update(configInputSchema.parse(request.body)));
  app.get('/v1/sessions', async () => ({sessions: store.list()}));
  app.post('/v1/sessions', async (request, reply) => {
    const input = z.object({title: z.string().trim().min(1).max(200).optional(), cwd: z.string().min(1).max(4096), mode: modeSchema}).strict().parse(request.body);
    const cwd = await workspace(input.cwd, options.workspaceRoot);
    return reply.code(201).send(store.create(cwd, input.mode, input.title));
  });
  app.get('/v1/sessions/:id', async request => store.get(idSchema.parse(request.params).id));
  app.post('/v1/sessions/:id/messages', async request => {
    const {id} = idSchema.parse(request.params);
    const {text} = z.object({text: z.string().trim().min(1).max(200000)}).strict().parse(request.body);
    await executor.startMessage(id, text); return {accepted: true};
  });
  app.post('/v1/sessions/:id/interrupt', async request => {await executor.interrupt(idSchema.parse(request.params).id); return {ok: true};});
  app.post('/v1/sessions/:id/mode', async request => {
    const {mode} = z.object({mode: modeSchema}).strict().parse(request.body);
    return executor.switchMode(idSchema.parse(request.params).id, mode);
  });
  app.post('/v1/sessions/:id/approvals', async request => {
    const {requestId, allow, updatedInput} = z.object({requestId: uuid, allow: z.boolean(), updatedInput: z.record(z.string(), z.unknown()).optional()}).strict().parse(request.body);
    executor.approve(idSchema.parse(request.params).id, requestId, allow, updatedInput); return {ok: true};
  });
  app.get('/v1/sessions/:id/events', async request => {
    const {after} = z.object({after: afterSchema}).parse(request.query);
    return store.replay(idSchema.parse(request.params).id, after);
  });
  app.get('/v1/files', async request => {
    const {sessionId, path} = z.object({sessionId: uuid, path: z.string().max(4096).default('')}).parse(request.query);
    return redactor.value(await readWorkspaceFile(store.get(sessionId).cwd, path));
  });
  app.get('/v1/events', {websocket: true, preValidation: async request => {const q = replayQuery.parse(request.query); store.get(q.sessionId);}}, (socket, request) => {
    const {sessionId, after} = replayQuery.parse(request.query);
    let replay = store.replay(sessionId, after);
    if (replay.truncated) {store.append(sessionId, 'system', {message: 'Replay gap: older events expired; reload history', truncated: true}); replay = store.replay(sessionId, after);}
    const handler = (event: BridgeEvent) => send(socket, event);
    store.emitter.on(sessionId, handler);
    socket.on('close', () => store.emitter.off(sessionId, handler));
    socket.on('error', () => store.emitter.off(sessionId, handler));
    for (const event of replay.events) send(socket, event);
  });
  app.get('/v1/sessions/:id/terminal', {websocket: true, preValidation: async request => {
    const session = store.get(idSchema.parse(request.params).id);
    if (session.mode !== 'cli') throw new BridgeError('WRONG_MODE', 'Terminal requires CLI mode', 409);
  }}, (socket, request) => {
    const {id} = idSchema.parse(request.params);
    let ready = false, dead = false;
    let processHandle: Awaited<ReturnType<Executor['terminal']>> | undefined;
    const handler = (event: BridgeEvent) => {
      if (event.type === 'terminal_output') send(socket, {type: 'output', data: event.payload.data});
      if (event.type === 'terminal_exit') {ready = false; send(socket, {type: 'exit', exitCode: event.payload.exitCode}); socket.close(1000, 'Executor exited');}
    };
    socket.on('close', () => {dead = true; store.emitter.off(id, handler);});
    socket.on('error', () => {dead = true; store.emitter.off(id, handler);});
    socket.on('message', raw => {
      try {
        if (!ready) throw new BridgeError('TERMINAL_NOT_READY', 'Wait for terminal attachment');
        const input = terminalInput.parse(JSON.parse(raw.toString()));
        if (store.get(id).mode !== 'cli') throw new BridgeError('WRONG_MODE', 'Terminal was detached');
        if (input.type === 'input') processHandle?.write(input.data); else processHandle?.resize(input.cols, input.rows);
      } catch (error) { send(socket, {type: 'error', error: {code: error instanceof BridgeError ? error.code : 'VALIDATION_ERROR', message: 'Terminal frame rejected'}}); }
    });
    store.emitter.on(id, handler);
    const previous = store.replay(id).events.filter(event => event.type === 'terminal_output').slice(-128);
    for (const event of previous) send(socket, {type: 'output', data: event.payload.data});
    void executor.terminal(id).then(handle => {processHandle = handle; ready = true; if (dead) store.emitter.off(id, handler);}).catch(error => {
      send(socket, {type: 'error', error: {code: error instanceof BridgeError ? error.code : 'TERMINAL_FAILED', message: 'Terminal attachment failed'}}); socket.close(1011, 'Terminal attachment failed');
    });
  });
  app.addHook('preClose', async () => {await executor.close();});
  app.addHook('onClose', async () => {store.close();});
  return {app, store, executor, config, redactor};
}
