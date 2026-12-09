import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {once} from 'node:events';
import {PhoneClient,PhoneRpcError,loopbackEndpoint} from '../src/client.js';
import {phoneTools,mcpResult} from '../src/tools.js';

const token='test-token-at-least-24-characters';
test('only loopback endpoints and strong tokens accepted',()=>{
 for(const url of ['https://evil.test/rpc','http://10.0.0.1/rpc','http://127.0.0.1@evil.test/rpc','http://127.0.0.1/rpc?token=x']) assert.throws(()=>loopbackEndpoint(url));
 assert.equal(loopbackEndpoint('http://127.0.0.1:8766/rpc').hostname,'127.0.0.1');
 assert.throws(()=>new PhoneClient({url:'http://127.0.0.1',token:'short'}));
});
test('validates node or coordinates and bounded commands',()=>{
 assert.equal(phoneTools.phone_tap.schema.safeParse({}).success,false);
 assert.equal(phoneTools.phone_tap.schema.safeParse({x:1,y:1,nodeId:'g1:1'}).success,false);
 assert.equal(phoneTools.phone_tap.schema.safeParse({x:1,y:1}).success,true);
 assert.equal(phoneTools.phone_shell.schema.safeParse({command:'id',channel:'root'}).success,true);
 assert.equal(phoneTools.phone_shell.schema.safeParse({command:'x'.repeat(2049),channel:'root'}).success,false);
 assert.equal(phoneTools.phone_open_app.schema.safeParse({packageName:'com.example;sh'}).success,false);
});
test('native screenshot becomes an MCP image',()=>{
 const result=mcpResult({ok:true,taskId:'t',callId:'c',channel:'accessibility',result:{base64:'iVBORw==',mimeType:'image/png',width:1}});
 assert.equal(result.content[0]?.type,'image');
 assert.equal(mcpResult({ok:false,taskId:'t',callId:'c',channel:'none',error:{code:'DISABLED',message:'Enable accessibility'}}).isError,true);
});
test('RPC correlates IDs, authenticates, and does not automatically replay unknown actions',async()=>{
 let requests=0;
 const server=createServer(async(req,res)=>{
  requests++; assert.equal(req.headers.authorization,'Bearer '+token);
  const chunks=[];for await(const chunk of req) chunks.push(chunk);
  const body=JSON.parse(Buffer.concat(chunks).toString());
  if(body.method==='drop'){req.socket.destroy();return;}
  res.setHeader('content-type','application/json');
  res.end(JSON.stringify({ok:true,taskId:body.taskId,callId:body.callId,channel:'intent',result:{method:body.method}}));
 });
 server.listen(0,'127.0.0.1');await once(server,'listening');
 const address=server.address(); assert.ok(address && typeof address==='object');
 try{
  const client=new PhoneClient({url:'http://127.0.0.1:'+address.port+'/rpc',token,taskId:'session-test'});
  assert.equal((await client.call('phone_capabilities',{})).result?.method,'phone_capabilities');
  await assert.rejects(()=>client.call('drop',{}),(e:unknown)=>e instanceof PhoneRpcError && e.code==='OUTCOME_UNKNOWN' && e.outcomeUnknown);
  assert.equal(requests,2);
 }finally{server.close();server.closeAllConnections();await once(server,'close');}
});
