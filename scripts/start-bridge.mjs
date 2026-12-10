#!/usr/bin/env node
import { randomBytes } from 'node:crypto';
import { mkdir,readFile,writeFile,access } from 'node:fs/promises';
import { constants } from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { resolve,delimiter } from 'node:path';
const root=fileURLToPath(new URL('../',import.meta.url));
const state=resolve(process.env.BRIDGE_STATE_DIR ?? resolve(root,'.state'));
await mkdir(state,{recursive:true,mode:0o700});
const tokenPath=resolve(state,'bridge.token');
let token=process.env.BRIDGE_TOKEN;
if(!token){try{token=(await readFile(tokenPath,'utf8')).trim();}catch(error){if(error.code!=='ENOENT')throw error;token=randomBytes(32).toString('hex');await writeFile(tokenPath,token+'\n',{mode:0o600,flag:'wx'});}}
if(token.length<24)throw new Error('BRIDGE_TOKEN must contain at least 24 characters');
if(process.argv.includes('--print-token')){console.log(token);process.exit(0);}
console.error('Claude Code Go bridge at http://127.0.0.1:'+(process.env.BRIDGE_PORT??8765));
console.error('Token stored in '+tokenPath+' (show explicitly: node scripts/start-bridge.mjs --print-token)');
const env={...process.env,BRIDGE_TOKEN:token,BRIDGE_STATE_DIR:state,PATH:resolve(root,'node_modules/.bin')+delimiter+process.env.PATH};
if(!env.CLAUDE_EXECUTABLE){const path=resolve(root,'.runtime/claude/node_modules/.bin/claude');try{await access(path,constants.X_OK);env.CLAUDE_EXECUTABLE=path;}catch{/* bridge resolves installed engine or SDK bundled CLI */}}
const child=spawn(process.execPath,[resolve(root,'packages/bridge/dist/main.js')],{env,stdio:'inherit'});
for(const signal of ['SIGINT','SIGTERM'])process.on(signal,()=>child.kill(signal));
child.once('error',error=>{console.error(error.message);process.exitCode=1;});
child.once('exit',(code,signal)=>{process.exitCode=code ?? (signal?130:1);});
