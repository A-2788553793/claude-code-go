/** Run inside the installed guest: node /opt/claude-code-go/runtime-smoke.mjs */
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {spawn, execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync, chmodSync, renameSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {startFixture,verifyBundledSdk} from './sdk-fixture.mjs';
import {verifyRenames} from './rename-smoke.mjs';

const renameAcceptance = verifyRenames();
const root = process.env.CCG_SMOKE_ROOT ?? '';
const project = root + '/opt/claude-code-go';
const claude = root + '/opt/claude/bin/claude';
const require = createRequire(project + '/package.json');
assert.equal(process.version, 'v24.22.1');
assert.match(execFileSync(claude, ['--version'], {encoding:'utf8', timeout:30000}), /2[.]1[.]337/);
const pty = require('node-pty');
await new Promise((resolve, reject) => {
  const child = pty.spawn('/bin/sh', ['-c', 'printf CCG_PTY_OK'], {name:'xterm-256color', cols:80, rows:24, cwd:tmpdir(), env:process.env});
  let output = '';
  const timer = setTimeout(() => {child.kill(); reject(new Error('PTY_TIMEOUT'));}, 10000);
  child.onData(data => {output += data;});
  child.onExit(event => {clearTimeout(timer); try {assert.equal(event.exitCode, 0); assert.match(output, /CCG_PTY_OK/); resolve();} catch (error) {reject(error);}});
});
const token = randomBytes(24).toString('hex');
const state = mkdtempSync(join(tmpdir(), 'ccg-smoke-'));
// Record legacy path-syscall compatibility without using it for configuration.
// On failure the report contains errno values only, never real user settings.
const filesystemCompatibility = {};
const probe = join(state, 'compatibility-probe');
writeFileSync(probe, 'fixture', {flag:'wx',mode:0o600});
for (const [name, operation] of [
  ['chmod', () => chmodSync(probe, 0o600)],
  ['rename', () => renameSync(probe, probe + '.renamed')],
]) {
  try {operation(); filesystemCompatibility[name] = 'OK';}
  catch (error) {filesystemCompatibility[name] = typeof error.code === 'string' ? error.code : 'UNKNOWN';}
}
rmSync(probe, {force:true}); rmSync(probe + '.renamed', {force:true});
const port = Number(process.env.CCG_SMOKE_PORT ?? '18765');
const fixture = await startFixture();
const server = spawn(process.execPath, [project + '/packages/bridge/dist/main.js'], {env:{...process.env, HOME:state, CLAUDE_CONFIG_DIR:join(state,'claude'), CI:'true', DISABLE_NON_ESSENTIAL_TRAFFIC:'1', CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:'1', NO_PROXY:'127.0.0.1,localhost', BRIDGE_TOKEN:token, BRIDGE_PORT:String(port), BRIDGE_STATE_DIR:state, BRIDGE_WORKSPACE_ROOT:state, CLAUDE_EXECUTABLE:claude}, stdio:['ignore','pipe','pipe']});
let stderr = '';
server.stderr.on('data', chunk => {stderr += chunk;});
try {
  let health;
  for (let attempt=0; attempt<100; attempt++) {
    if (server.exitCode !== null) throw new Error('BRIDGE_EXIT: ' + stderr);
    try {health = await fetch('http://127.0.0.1:' + port + '/v1/health', {headers:{Authorization:'Bearer ' + token}, signal:AbortSignal.timeout(1000)}); if (health.ok) break;} catch {}
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.ok(health?.ok, 'Bridge never became healthy: ' + stderr);
  const body = await health.json();
  assert.equal(body.ok, true);
  const denied = await fetch('http://127.0.0.1:' + port + '/v1/health');
  assert.equal(denied.status, 401);
  const sdk = await verifyBundledSdk({baseUrl:'http://127.0.0.1:'+port,token,state,fixture}).catch(error => {
    throw new Error(error.message + '\nFILESYSTEM_COMPATIBILITY: ' + JSON.stringify(filesystemCompatibility) + '\nBRIDGE_STDERR: ' + stderr, {cause:error});
  });
  console.log(JSON.stringify({ok:true,node:process.version,claude:'2.1.337',pty:true,bridgeHealth:true,authenticated:true,renameCases:renameAcceptance.cases,filesystemCompatibility,...sdk}));
} finally {
  server.kill('SIGTERM');
  await Promise.race([new Promise(resolve=>server.once('exit',resolve)),new Promise(resolve=>setTimeout(resolve,3000))]);
  if (server.exitCode === null) server.kill('SIGKILL');
  await fixture.close();
  rmSync(state,{recursive:true,force:true});
}
