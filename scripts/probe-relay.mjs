#!/usr/bin/env node
// Opt-in real requests: never run in CI. Reports statuses, not model text or keys.
import { createRequire } from 'node:module';
import { spawn } from 'node:child_process';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const root=fileURLToPath(new URL('../',import.meta.url));
const require=createRequire(new URL('../packages/bridge/package.json',import.meta.url));
if(!process.argv.includes('--run')){console.log('Usage: ANTHROPIC_BASE_URL=... ANTHROPIC_API_KEY=... node scripts/probe-relay.mjs --run [--interactive]');process.exit(0);}
if(Boolean(process.env.ANTHROPIC_API_KEY)===Boolean(process.env.ANTHROPIC_AUTH_TOKEN))throw new Error('Set exactly one of ANTHROPIC_API_KEY / ANTHROPIC_AUTH_TOKEN');
const env={...process.env};delete env.CLAUDECODE;
const cli=env.CLAUDE_EXECUTABLE??resolve(root,'.runtime/claude/node_modules/.bin/claude');
const model=env.ANTHROPIC_MODEL;
const prompt='Reply with exactly CLAUDE_CODE_GO_OK. Do not use tools.';
const results=[];
async function runStream(){return await new Promise(resolveResult=>{
 const args=['-p',prompt,'--output-format','stream-json','--verbose','--include-partial-messages',...(model?['--model',model]:[])];
 const child=spawn(cli,args,{env,stdio:['ignore','pipe','pipe']});let bytes=0;let result=false;let pending='';
 const timeout=setTimeout(()=>child.kill('SIGTERM'),90000);
 child.stdout.on('data',chunk=>{bytes+=chunk.length;pending+=chunk.toString();let i;while((i=pending.indexOf('\n'))>=0){const line=pending.slice(0,i);pending=pending.slice(i+1);try{const m=JSON.parse(line);if(m.type==='result'&&!m.is_error)result=true;}catch{}}if(bytes>1024*1024)child.kill('SIGTERM');});
 child.stderr.resume();child.on('error',()=>{clearTimeout(timeout);resolveResult({path:'stream-json',ok:false,error:'spawn failed; verify executable'});});
 child.on('close',code=>{clearTimeout(timeout);resolveResult({path:'stream-json',ok:code===0&&result,exitCode:code,bytes});});
});}
results.push(await runStream());
try{
 const {query}=await import(require.resolve('@anthropic-ai/claude-agent-sdk'));
 const controller=new AbortController();const timeout=setTimeout(()=>controller.abort(),90000);let success=false;let messages=0;
 try{for await(const message of query({prompt,options:{env,abortController:controller,pathToClaudeCodeExecutable:cli,permissionMode:'default',maxTurns:1,tools:[],...(model?{model}:{})}})){messages++;if(message.type==='result'&&!message.is_error)success=true;}}
 finally{clearTimeout(timeout);}
 results.push({path:'sdk',ok:success,messages});
}catch{results.push({path:'sdk',ok:false,error:'SDK request failed; inspect provider configuration without logging credentials'});}
if(process.argv.includes('--interactive')){
 try{
 const pty=require('node-pty'); const terminal=pty.spawn(cli,model?['--model',model]:[],{name:'xterm-256color',cols:100,rows:30,cwd:process.cwd(),env});
 console.error('Interactive compatibility probe: finish first-run trust/login if prompted, send a message, then exit Claude. Transcript is not persisted.');
 terminal.onData(data=>process.stdout.write(data));const onData=data=>terminal.write(data.toString());process.stdin.on('data',onData);const wasRaw=process.stdin.isRaw;if(process.stdin.isTTY)process.stdin.setRawMode(true);process.stdin.resume();
 const exit=await new Promise(r=>terminal.onExit(r));process.stdin.removeListener('data',onData);if(process.stdin.isTTY)process.stdin.setRawMode(Boolean(wasRaw));process.stdin.pause();
 results.push({path:'interactive-cli',exitCode:exit.exitCode,ok:exit.exitCode===0,manualReviewRequired:true});
 }catch{results.push({path:'interactive-cli',ok:false,error:'PTY launch failed'});}
}else results.push({path:'interactive-cli',ok:null,note:'Run --interactive and manually confirm response/tool approval'});
console.log(JSON.stringify({time:new Date().toISOString(),results},null,2));
process.exitCode=results.some(r=>r.ok===false)?1:0;
