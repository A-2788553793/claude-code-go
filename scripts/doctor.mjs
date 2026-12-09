#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { access } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';
const root=fileURLToPath(new URL('../',import.meta.url));
const require=createRequire(new URL('../packages/bridge/package.json',import.meta.url));
const checks=[];
function add(name,ok,detail){checks.push({name,ok,detail});}
add('Node 24 LTS',Number(process.versions.node.split('.')[0])===24,process.version+' '+process.platform+'/'+process.arch);
for(const p of ['packages/bridge/dist/main.js','packages/phone-mcp/dist/index.js']){
 try{await access(resolve(root,p));add(p,true,'built');}catch{add(p,false,'Run pnpm build');}
}
const cli=process.env.CLAUDE_EXECUTABLE || resolve(root,'.runtime/claude/node_modules/.bin/claude');
const version=spawnSync(cli,['--version'],{encoding:'utf8',timeout:15000});
add('Official Claude Code',version.status===0,version.status===0?version.stdout.trim():'Set CLAUDE_EXECUTABLE or run scripts/install-claude.sh');
try{const pty=require('node-pty'); const term=pty.spawn('/bin/sh',['-c','printf pty-ok'],{cols:80,rows:24,cwd:root,env:process.env});let out='';term.onData(d=>out+=d);const status=await new Promise(r=>term.onExit(r));add('node-pty',status.exitCode===0 && out.includes('pty-ok'),out.trim());}catch(error){add('node-pty',false,String(error.message));}
add('Bridge token',Boolean(process.env.BRIDGE_TOKEN?.length>=24),'BRIDGE_TOKEN >=24 characters required at launch');
add('Phone RPC',Boolean(process.env.PHONE_RPC_TOKEN),'Optional; native App starts authenticated loopback RPC');
console.log(JSON.stringify({time:new Date().toISOString(),checks},null,2));
process.exitCode=checks.filter(c=>c.name!=='Phone RPC').every(c=>c.ok)?0:1;
