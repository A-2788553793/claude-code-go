import test from 'node:test';
import assert from 'node:assert/strict';
import {diagnose,Diagnostics,type UpstreamFailure} from '../src/diagnostics.js';
import {startProtocolAdapter} from '../src/protocol/index.js';
import {Deliverables} from '../src/deliverables.js';
import {mkdtemp,mkdir,writeFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

test('HTTP, network, protocol and quota diagnostics',()=>{
  for(const status of [400,401,402,403,404,413,429,500,503,529]){
    assert.equal(diagnose('bad',status).code,'HTTP_'+status);
    for(const word of ['quota','balance','余额','额度'])assert.equal(diagnose(word,status).category,'quota');
  }
  for(const [message,code] of Object.entries({
    ENOTFOUND:'NET_DNS',ECONNREFUSED:'NET_REFUSED',ETIMEDOUT:'NET_TIMEOUT',CERT_HAS_EXPIRED:'NET_TLS',
    '<html>':'RELAY_HTML','Invalid JSON':'RELAY_BAD_JSON','Stream cut':'STREAM_CUT',other:'UNKNOWN'
  }))assert.equal(diagnose(message).code,code);
  const d=new Diagnostics();
  for(let i=0;i<60;i++)d.record(undefined,'https://test/path'+i+'?private',Date.now(),200);
  assert.equal(d.requests.length,50);
  assert.equal(d.requests[0]?.path,'/path59');
  assert.ok(!JSON.stringify(d.requests).includes('private'));
});

for(const protocol of ['anthropic','openai-chat','openai-responses'] as const)
for(const authType of ['api-key','bearer'] as const)
test(protocol+' '+authType+' preserves upstream status and isolates attempts',async t=>{
  const diagnostics=new Diagnostics(), failures:UpstreamFailure[]=[];
  diagnostics.onFailure=(session,failure)=>{assert.equal(session,'one');failures.push(failure);};
  const credential='actual-credential';
  const adapter=await startProtocolAdapter({protocol,authType,credential,diagnostics,baseUrl:'https://relay.test/prefix',
    fetch:async(url,init)=>{
      const headers=new Headers(init?.headers);
      if(protocol==='anthropic'){
        assert.equal(url,'https://relay.test/prefix/v1/messages?beta=true');
        assert.equal(headers.get('anthropic-beta'),'test');
      }
      assert.equal(headers.get('x-api-key'),authType==='api-key' ? credential : null);
      assert.equal(headers.get('authorization'),authType==='bearer' ? 'Bearer '+credential : null);
      return new Response('quota '+credential,{status:529,headers:{'retry-after':'1'}});
    }});
  t.after(()=>adapter.close());
  const key=adapter.issue!('one');
  for(let n=1;n<=2;n++){
    const response=await fetch(adapter.url+'/v1/messages?beta=true',{method:'POST',headers:{'x-api-key':key,'anthropic-beta':'test'},body:JSON.stringify({model:'test',messages:[]})});
    assert.equal(response.status,529);
    assert.equal(response.headers.get('retry-after'),'1');
    assert.ok(!(await response.text()).includes(credential));
    assert.equal(failures.at(-1)?.attempt,n);
    assert.equal(failures.at(-1)?.category,'quota');
  }
  assert.ok(!JSON.stringify(failures).includes(credential));
  adapter.revoke!('one');
  assert.equal((await fetch(adapter.url+'/v1/messages',{method:'POST',headers:{'x-api-key':key}})).status,401);
});

test('shell output, tool paths, deleted files and exclusions',async t=>{
  const dir=await mkdtemp(join(tmpdir(),'deliver-'));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  const root=join(dir,'output');
  await mkdir(join(root,'.git'),{recursive:true});
  await writeFile(join(root,'old'),'unchanged');
  const files=new Deliverables(dir,root);
  await files.start();
  files.tool('Edit',{file_path:'source'});
  files.tool('Write',{file_path:'missing'});
  await writeFile(join(dir,'source'),'ok');
  await writeFile(join(root,'.git','hidden'),'ignore');
  await writeFile(join(root,'image.png'),'img');
  assert.deepEqual(await files.finish(),[join(root,'image.png'),join(dir,'source')]);
});

for(const protocol of ['anthropic','openai-chat','openai-responses'] as const)
test(protocol+' reports failed attempts, network errors, malformed responses and a successful retry',async t=>{
  const diagnostics=new Diagnostics();
  const cases=[
    [401,'bad key','HTTP_401'],[404,'model unavailable','HTTP_404'],[429,'slow down','HTTP_429'],
    [0,'ENOTFOUND','NET_DNS'],[200,'<html>login</html>','RELAY_HTML'],[200,'{bad','RELAY_BAD_JSON'],
    [200,'{"ok":true}','']
  ] as const;
  let index=0;
  const adapter=await startProtocolAdapter({protocol,diagnostics,credential:'fixture-dummy',baseUrl:'https://test.invalid',
    fetch:async()=>{
      const [status,text]=cases[index]!;
      if(!status)throw new TypeError('fetch failed',{cause:Object.assign(new Error('lookup failed'),{code:text})});
      const valid=protocol==='openai-chat'?{choices:[{message:{content:'ok'}}]}:
        protocol==='openai-responses'?{output:[],output_text:'ok'}:{type:'message',content:[]};
      return new Response(text==='{"ok":true}'?JSON.stringify(valid):text,{status});
    }});
  t.after(()=>adapter.close());
  for(const [status,,code] of cases){
    const res=await fetch(adapter.url+'/v1/messages',{method:'POST',headers:{'x-api-key':adapter.token},body:JSON.stringify({model:'test',messages:[]})});
    await res.text();
    if(status>=400)assert.equal(res.status,status);
    assert.equal(diagnostics.requests[0]?.code,code);
    index++;
  }
});
