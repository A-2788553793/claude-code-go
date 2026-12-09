#!/usr/bin/env node
// Uses only loopback synthetic Anthropic responses. This does not validate any relay.
import {createServer} from 'node:http';
import {once} from 'node:events';
import {mkdtemp,rm,mkdir} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawn,spawnSync} from 'node:child_process';
import {createRequire} from 'node:module';
const root=fileURLToPath(new URL('../',import.meta.url));
const require=createRequire(new URL('../packages/bridge/package.json',import.meta.url));
const marker='CLAUDE_CODE_GO_FIXTURE_OK';
const home=await mkdtemp(resolve(tmpdir(),'ccg-fixture-'));
const cli=process.env.CLAUDE_EXECUTABLE??resolve(root,'.runtime/claude/node_modules/.bin/claude');
const requests=[];
const server=createServer(async(req,res)=>{
 const chunks=[];let size=0;for await(const chunk of req){size+=chunk.length;if(size>8*1024*1024){res.writeHead(413).end();return;}chunks.push(chunk);}
 const path=new URL(req.url,'http://127.0.0.1').pathname;
 requests.push({method:req.method,path});
 if(path.endsWith('/count_tokens')){res.setHeader('content-type','application/json');res.end(JSON.stringify({input_tokens:50}));return;}
 if(!path.endsWith('/messages')){res.setHeader('content-type','application/json');res.end('{}');return;}
 let body;try{body=JSON.parse(Buffer.concat(chunks).toString());}catch{res.writeHead(400).end();return;}
 const message={id:'msg_ccg_fixture_'+requests.length,type:'message',role:'assistant',model:body.model??'fixture-model',content:[{type:'text',text:marker}],stop_reason:'end_turn',stop_sequence:null,usage:{input_tokens:50,output_tokens:12,cache_creation_input_tokens:0,cache_read_input_tokens:0}};
 if(!body.stream){res.setHeader('content-type','application/json');res.end(JSON.stringify(message));return;}
 res.writeHead(200,{'content-type':'text/event-stream','cache-control':'no-cache','connection':'keep-alive','request-id':message.id});
 const send=(type,data)=>res.write('event: '+type+'\ndata: '+JSON.stringify({type,...data})+'\n\n');
 send('message_start',{message:{...message,content:[],stop_reason:null,usage:{input_tokens:50,output_tokens:0}}});
 send('content_block_start',{index:0,content_block:{type:'text',text:''}});
 send('content_block_delta',{index:0,delta:{type:'text_delta',text:marker}});
 send('content_block_stop',{index:0});
 send('message_delta',{delta:{stop_reason:'end_turn',stop_sequence:null},usage:{output_tokens:12}});
 send('message_stop',{});res.end();
});
server.listen(0,'127.0.0.1');await once(server,'listening');
const address=server.address();
const env={PATH:process.env.PATH??'',HOME:home,TERM:'xterm-256color',LANG:'C.UTF-8',ANTHROPIC_BASE_URL:'http://127.0.0.1:'+address.port,ANTHROPIC_API_KEY:'fixture-key-never-valid',ANTHROPIC_MODEL:'claude-sonnet-4-6',CLAUDE_CONFIG_DIR:resolve(home,'config'),DISABLE_NON_ESSENTIAL_TRAFFIC:'1',CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC:'1',NO_PROXY:'127.0.0.1,localhost',CI:'true'};
await mkdir(env.CLAUDE_CONFIG_DIR,{recursive:true});
const results=[];
try{
 const stream=await new Promise(resolveResult=>{
  const child=spawn(cli,['-p','Reply with the fixture marker. Do not call tools.','--output-format','stream-json','--verbose','--include-partial-messages','--tools','','--model',env.ANTHROPIC_MODEL],{cwd:home,env,stdio:['ignore','pipe','pipe']});
  let output='',stderr='';const timeout=setTimeout(()=>child.kill('SIGKILL'),60000);
  child.stdout.on('data',b=>{if(output.length<2*1024*1024)output+=b.toString();});
  child.stderr.on('data',b=>{if(stderr.length<4096)stderr+=b.toString();});
  child.on('error',error=>{clearTimeout(timeout);resolveResult({path:'official-cli-stream-json',ok:false,error:error.message});});
  child.on('close',code=>{clearTimeout(timeout);resolveResult({path:'official-cli-stream-json',ok:code===0&&output.includes(marker),exitCode:code,events:output.trim().split('\n').length,...(code!==0?{diagnostic:stderr}:{} )});});
 });results.push(stream);
 const {query}=await import(require.resolve('@anthropic-ai/claude-agent-sdk'));
 const abortController=new AbortController();const timeout=setTimeout(()=>abortController.abort(),60000);let found=false;let count=0;let sdkQuery;
 try{
  sdkQuery=query({prompt:'Reply with the fixture marker. Do not call tools.',options:{cwd:home,env,pathToClaudeCodeExecutable:cli,model:env.ANTHROPIC_MODEL,abortController,tools:[],settingSources:[],includePartialMessages:true,maxTurns:1,canUseTool:async()=>({behavior:'deny',message:'No tools in fixture test'})}});
  for await(const message of sdkQuery){count++;if(JSON.stringify(message).includes(marker))found=true;}
  results.push({path:'official-agent-sdk',ok:found,messages:count});
 }catch(error){results.push({path:'official-agent-sdk',ok:false,error:error.message});}
 finally{clearTimeout(timeout);sdkQuery?.close();}
 // Real Fastify handlers -> real Agent SDK -> official CLI -> fixture Messages endpoint.
 const {createBridge}=await import('../packages/bridge/dist/server.js');
 const bridgeToken='fixture-bridge-token-at-least-24-characters';
 const bridge=await createBridge({token:bridgeToken,stateDir:resolve(home,'bridge-state'),workspaceRoot:home,env:{...env,PHONE_RPC_TOKEN:'fixture-phone-token-at-least-24-characters'}});
 const headers={authorization:'Bearer '+bridgeToken};
 try{
  const config=await bridge.app.inject({method:'PUT',url:'/v1/config',headers,payload:{baseUrl:env.ANTHROPIC_BASE_URL,authType:'api-key',credential:env.ANTHROPIC_API_KEY,model:env.ANTHROPIC_MODEL,claudeExecutable:cli}});
  if(config.statusCode!==200)throw new Error('Bridge config HTTP '+config.statusCode);
  const created=await bridge.app.inject({method:'POST',url:'/v1/sessions',headers,payload:{cwd:home,mode:'desktop'}});
  if(created.statusCode!==201)throw new Error('Bridge create HTTP '+created.statusCode);
  const session=created.json();
  let timer,listener;
  const finished=new Promise((resolveDone,reject)=>{
   timer=setTimeout(()=>reject(new Error('Bridge completion timeout')),60000);
   listener=event=>{if(event.sessionId===session.id&&event.type==='status'&&['idle','error'].includes(event.payload.status))resolveDone();};
   bridge.store.emitter.on(session.id,listener);
  });
  try{
   const sent=await bridge.app.inject({method:'POST',url:'/v1/sessions/'+session.id+'/messages',headers,payload:{text:'Reply with the fixture marker. Do not call tools.'}});
   if(sent.statusCode!==200)throw new Error('Bridge message HTTP '+sent.statusCode);
   await finished;
   const replay=await bridge.app.inject({method:'GET',url:'/v1/sessions/'+session.id+'/events?after=0',headers});
   const events=replay.json().events;
   const ok=events.some(e=>e.type==='user_message')&&events.some(e=>e.type==='assistant_message'&&e.payload.text.includes(marker))&&!events.some(e=>e.type==='error'||(e.type==='result'&&e.payload.isError));
   results.push({path:'bridge-http-to-official-sdk',ok,eventTypes:events.map(e=>e.type)});
  }finally{clearTimeout(timer);bridge.store.emitter.off(session.id,listener);}
 }catch(error){results.push({path:'bridge-http-to-official-sdk',ok:false,error:error.message});}
 finally{await bridge.app.close();}
 const version=spawnSync(cli,['--version'],{env,encoding:'utf8'}).stdout?.trim()??'unknown';
 console.log(JSON.stringify({kind:'synthetic-loopback-fixture',notRelayValidation:true,claudeVersion:version,results,requests},null,2));
 process.exitCode=results.every(r=>r.ok)?0:1;
}finally{
 server.close();server.closeAllConnections();await once(server,'close');
 const expected=resolve(tmpdir());if(!home.startsWith(expected+'/ccg-fixture-'))throw new Error('Cleanup path mismatch');
 await rm(home,{recursive:true,force:true});
}
