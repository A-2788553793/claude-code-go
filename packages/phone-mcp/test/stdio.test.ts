import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js';

test('actual MCP stdio negotiates, lists tools and routes screenshot to native RPC', {timeout:15000}, async()=>{
 const token='stdio-test-token-more-than-24-chars';
 const server=createServer(async(req,res)=>{
  assert.equal(req.headers.authorization,'Bearer '+token);
  const chunks=[]; for await(const chunk of req) chunks.push(chunk);
  const body=JSON.parse(Buffer.concat(chunks).toString());
  res.setHeader('content-type','application/json');
  res.end(JSON.stringify({ok:true,taskId:body.taskId,callId:body.callId,channel:'accessibility',result:body.method==='phone_screenshot'?{base64:'iVBORw0KGgo=',mimeType:'image/png',width:1,height:1}:{accessibility:true}}));
 });
 server.listen(0,'127.0.0.1'); await once(server,'listening');
 const address=server.address(); assert.ok(address && typeof address==='object');
 const require=createRequire(import.meta.url);
 const transport=new StdioClientTransport({command:process.execPath,args:[require.resolve('tsx/cli'),fileURLToPath(new URL('../src/index.ts',import.meta.url))],env:{PATH:process.env.PATH??'',PHONE_RPC_URL:'http://127.0.0.1:'+address.port+'/rpc',PHONE_RPC_TOKEN:token},stderr:'pipe'});
 const client=new Client({name:'claude-code-go-test',version:'0.1.0'});
 try{
  await client.connect(transport);
  const listed=await client.listTools(); assert.equal(listed.tools.length,10);
  assert.ok(listed.tools.find(t=>t.name==='phone_tap'));
  const screenshot=await client.callTool({name:'phone_screenshot',arguments:{}});
  assert.ok(Array.isArray(screenshot.content)); assert.equal(screenshot.content[0].type,'image');
  const invalid=await client.callTool({name:'phone_swipe',arguments:{x1:-1}}); assert.equal(invalid.isError,true);
 }finally{await client.close();server.close();server.closeAllConnections();await once(server,'close');}
});
