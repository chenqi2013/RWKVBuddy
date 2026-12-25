import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join,dirname,resolve } from 'node:path';
import { PNG } from 'pngjs';
import { AgentRun } from '../src/engine.mjs';
import { requestCloudImage } from '../src/cloud-images.mjs';
import { Provider } from '../src/provider.mjs';
import { Pool } from '../src/runtime.mjs';

// One-pixel fixture for transport and file integrity checks.
const png = PNG.sync.write({width:1,height:1,data:Buffer.from([0,0,0,255])});
async function fixture(t) {
  const root=await mkdtemp(join(tmpdir(),'buddy-images-'));
  const requests=[];
  const server=createServer(async(req,res)=>{
    const parts=[];
    for await (const part of req) parts.push(part);
    const raw=Buffer.concat(parts);
    requests.push({path:req.url,raw,headers:req.headers});
    if (raw.includes('simulate-slow-service')) return; // Wait until the client cancels.
    res.setHeader('Content-Type','application/json');
    if(raw.includes('denied')) {
      res.statusCode=400;
      return res.end(JSON.stringify({error:{code:'model_not_found',message:'test-credential and private text'}}));
    }
    if(raw.includes('internal-url'))return res.end(JSON.stringify({data:[{url:'https://127.0.0.1/secret'}]}));
    if(raw.includes('bad-data'))return res.end(JSON.stringify({data:[{b64_json:'AAAA'}]}));
    res.end(JSON.stringify({data:[{b64_json:png.toString('base64')}]}));
  });
  await new Promise(done=>server.listen(0,'127.0.0.1',done));
  t.after(async()=>{
    server.closeAllConnections();server.close();
    assert.equal(dirname(resolve(root)),resolve(tmpdir()));
    assert.ok(root.startsWith(join(tmpdir(),'buddy-images-')));
    await rm(root,{recursive:true,force:true});
  });
  const config={baseUrl:'http://127.0.0.1:'+server.address().port+'/v1',model:'gpt-image-2.6-flare',
    protocol:'chat',cloudProvider:'custom',executionLocation:'cloud',apiKey:'test-credential'};
  const command={mode:'rwkv',config,sourceMode:'text',question:'绘制一朵花',
    media:{kind:'text',cloud:true,size:'1024x1024'},routing:{mode:'cloud',cloud:config,deviceOnly:true}};
  const run=(args={})=>new AgentRun({...structuredClone(command),...args},root,()=>{}).execute();
  return {root,requests,run,config,command};
}

test('legacy GPT Image profile generates a real artifact and uses verified bytes for the next edit',async t=>{
  const {run,requests,root,config}=await fixture(t);
  const first=await run();
  assert.equal(first.status,'completed',first.error);
  const phases=first.events.filter(e=>e.type==='trace.delta').map(e=>e.payload.phase);
  assert.deepEqual(phases,['image_sending','image_waiting','image_receiving','image_checking','image_saving']);
  assert.equal(first.traces[0].httpStatus,200);
  assert.equal(first.traces[0].imageBytes,png.length);
  assert.equal(first.privateData,undefined);
  assert.equal(first.routing.decisions[0].location,'cloud');
  assert.equal(requests[0].path,'/v1/images/generations');
  assert.deepEqual(JSON.parse(requests[0].raw),{model:config.model,prompt:first.question,n:1,size:'1024x1024'});
  assert.equal(requests[0].headers.authorization,'Bearer test-credential');
  assert.deepEqual(await readFile(first.deliverables[0].path),png);
  const edit={question:'换成红色',media:{kind:'image',cloud:true,previous:true},
    conversationId:first.id,parentRunId:first.id,mediaParent:first};
  const denied=await run(edit);
  assert.match(denied.error,/确认/);
  assert.equal(requests.length,1);
  const second=await run({...edit,confirmImageUpload:true});
  assert.equal(second.status,'completed',second.error);
  assert.equal(second.traces[0].input.referenceBytes,png.length);
  assert.ok(second.events.some(e=>e.payload.phase==='image_waiting'));
  assert.equal(requests[1].path,'/v1/images/edits');
  assert.match(requests[1].headers['content-type'],/^multipart\/form-data; boundary=/);
  assert.ok(requests[1].raw.includes(png));
  assert.ok(requests[1].raw.includes('换成红色'));
  assert.equal(requests[1].headers['x-litellm-session-id'],requests[0].headers['x-litellm-session-id']);
  for(const id of [first.id,second.id]){
    for(const file of ['events.jsonl','run.json']){
      const log=await readFile(join(root,id,file),'utf8');
      assert.ok(!log.includes('test-credential'));
      assert.ok(!log.includes(png.toString('base64')));
    }
  }
});

test('delayed cloud response records the waiting stage before cancellation with no retry', {timeout:5000},async t=>{
  const {root,command,requests}=await fixture(t);
  let notify;
  const waiting=new Promise(resolve=>{notify=resolve;});
  const job=new AgentRun({...command,question:'simulate-slow-service'},root,e=>{
    if (e.type==='trace.delta' && e.payload.phase==='image_waiting') notify();
  });
  t.after(()=>job.cancel());
  const done=job.execute();
  await waiting;
  const live=JSON.parse(await readFile(join(root,job.id,'run.json'),'utf8'));
  assert.equal(live.traces[0].phase,'image_waiting');
  assert.equal(live.traces[0].status,'running');
  assert.equal(live.traces[0].httpStatus,undefined);
  job.cancel('client');
  const state=await done;
  assert.equal(state.status,'cancelled');
  assert.equal(state.cancelSource,'client');
  assert.equal(state.traces[0].phase,'image_waiting');
  assert.equal(state.deliverables.length,0);
  assert.equal(requests.length,1);
});

test('cloud image requests honor financial, project, keyword and private restrictions before HTTP',async t=>{
  const {run,requests,command}=await fixture(t);
  for(const args of [{question:'绘制银行流水表'},{privateData:true},{project:{root:'private',authorized:false}},
    {routing:{...command.routing,sensitiveWords:['一朵花']}}]){
    const state=await run(args);
    assert.notEqual(state.status,'completed');
    assert.equal(state.privateData,true);
  }
  assert.equal(requests.length,0);
});

test('no chat fallback, no leaking service errors, no private image downloads',async t=>{
  const {config,requests,run}=await fixture(t);
  const signal=AbortSignal.timeout(8000);
  await assert.rejects(new Provider(config,new Pool(1)).generate('test',{},signal),/生图模型/);
  assert.equal(requests.length,0);
  const failed=await run({question:'denied'});
  assert.match(failed.error,/400.*模型权限/);
  assert.doesNotMatch(JSON.stringify(failed),/test-credential|private text/);
  assert.equal(requests.length,1);
  await assert.rejects(requestCloudImage(config,'internal-url',signal),/下载失败/);
  await assert.rejects(requestCloudImage(config,'bad-data',signal),/格式无效/);
  const custom={...config,modelType:'image',model:'vendor-alias',baseUrl:config.baseUrl+'/images/generations'};
  const result=await requestCloudImage(custom,'test',signal);
  assert.equal(requests.at(-1).path,'/v1/images/generations');
  assert.deepEqual(result.bytes,png);
});
