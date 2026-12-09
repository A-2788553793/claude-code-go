/** Loopback-only Anthropic fixture; no valid credentials or relay dependency. */
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {once} from 'node:events';

export async function startFixture() {
  const marker = 'CCG_BUNDLED_SDK_FIXTURE_OK';
  const requests = [];
  const server = createServer(async (req, res) => {
    try {
      const chunks = []; let bytes = 0;
      for await (const chunk of req) {bytes += chunk.length; if (bytes > 8*1024*1024) {res.writeHead(413).end(); return;} chunks.push(chunk);}
      const path = new URL(req.url, 'http://127.0.0.1').pathname;
      requests.push(path);
      if (path.endsWith('/count_tokens')) {res.setHeader('content-type','application/json'); res.end(JSON.stringify({input_tokens:50})); return;}
      if (!path.endsWith('/messages')) {res.setHeader('content-type','application/json'); res.end('{}'); return;}
      const body = JSON.parse(Buffer.concat(chunks).toString());
      const message = {id:'msg_ccg_' + requests.length,type:'message',role:'assistant',model:body.model??'claude-sonnet-4-6',content:[{type:'text',text:marker}],stop_reason:'end_turn',stop_sequence:null,usage:{input_tokens:50,output_tokens:12,cache_creation_input_tokens:0,cache_read_input_tokens:0}};
      if (!body.stream) {res.setHeader('content-type','application/json');res.end(JSON.stringify(message));return;}
      res.writeHead(200,{'content-type':'text/event-stream','cache-control':'no-cache','request-id':message.id});
      const send=(type,data)=>res.write('event: '+type+'\ndata: '+JSON.stringify({type,...data})+'\n\n');
      send('message_start',{message:{...message,content:[],stop_reason:null,usage:{input_tokens:50,output_tokens:0}}});
      send('content_block_start',{index:0,content_block:{type:'text',text:''}});
      send('content_block_delta',{index:0,delta:{type:'text_delta',text:marker}});
      send('content_block_stop',{index:0});
      send('message_delta',{delta:{stop_reason:'end_turn',stop_sequence:null},usage:{output_tokens:12}});
      send('message_stop',{});res.end();
    } catch (error) {res.writeHead(500).end(String(error));}
  });
  server.listen(0,'127.0.0.1'); await once(server,'listening');
  return {marker, requests, baseUrl:'http://127.0.0.1:'+server.address().port,
    async close() {server.close(); server.closeAllConnections(); if (server.listening) await once(server,'close');}};
}

export async function verifyBundledSdk({baseUrl,token,state,fixture}) {
  const request = async (path, method='GET', payload) => {
    const response = await fetch(baseUrl+path,{method,headers:{authorization:'Bearer '+token,'content-type':'application/json'},...(payload?{body:JSON.stringify(payload)}:{}),signal:AbortSignal.timeout(15000)});
    const text = await response.text();
    assert.ok(response.ok, method+' '+path+' HTTP '+response.status+': '+text);
    return JSON.parse(text);
  };
  // Deliberately omit claudeExecutable: persisted settings must retain the
  // packaged CLAUDE_EXECUTABLE fallback supplied by the native launcher.
  await request('/v1/config','PUT',{baseUrl:fixture.baseUrl,authType:'api-key',credential:'synthetic-never-valid-key',model:'claude-sonnet-4-6'});
  const session=await request('/v1/sessions','POST',{cwd:state,mode:'desktop'});
  await request('/v1/sessions/'+session.id+'/messages','POST',{text:'Reply with the fixture marker. Do not call tools.'});
  let events = [];
  for (let attempt=0;attempt<300;attempt++) {
    events=(await request('/v1/sessions/'+session.id+'/events?after=0')).events;
    const failure=events.find(e=>e.type==='error'||(e.type==='result'&&e.payload.isError));
    assert.ok(!failure,'SDK_EXECUTION_FAILED: '+JSON.stringify(failure));
    if (events.some(e=>e.type==='status'&&e.payload.status==='idle')) break;
    await new Promise(resolve=>setTimeout(resolve,200));
  }
  assert.ok(events.some(e=>e.type==='assistant_message'&&e.payload.text.includes(fixture.marker)), 'MISSING_SDK_MARKER: '+JSON.stringify(events));
  assert.ok(events.some(e=>e.type==='status'&&e.payload.status==='idle'),'SDK_COMPLETION_TIMEOUT');
  assert.ok(fixture.requests.some(path=>path.endsWith('/messages')), 'SDK_DID_NOT_REACH_FIXTURE');
  return {bundledSdk:true,fixtureRequests:fixture.requests.length};
}
