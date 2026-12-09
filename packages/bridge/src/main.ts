import { homedir } from 'node:os';
import { resolve } from 'node:path';
import { createBridge } from './server.js';
import { Redactor } from './security.js';

const redactor = new Redactor(Object.entries(process.env).filter(([key]) => /TOKEN|KEY|SECRET|PASSWORD/i.test(key)).map(([,value]) => value));
try {
  const token = process.env.BRIDGE_TOKEN ?? '';
  const port = Number(process.env.BRIDGE_PORT ?? '8765');
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Invalid BRIDGE_PORT');
  const {app} = await createBridge({token, stateDir: process.env.BRIDGE_STATE_DIR ?? resolve(homedir(), '.claude-code-go'), workspaceRoot: process.env.BRIDGE_WORKSPACE_ROOT});
  await app.listen({host: '127.0.0.1', port});
  process.stderr.write('Claude Code Go bridge listening on 127.0.0.1:' + port + '\n');
  let closing = false;
  const close = async () => {if (closing) return; closing = true; try {await app.close();} catch (error) {process.stderr.write(redactor.text(String(error)) + '\n'); process.exitCode = 1;}};
  process.once('SIGINT', () => {void close();}); process.once('SIGTERM', () => {void close();});
} catch (error) {process.stderr.write(redactor.text(error instanceof Error ? error.message : String(error)) + '\n'); process.exitCode = 1;}
