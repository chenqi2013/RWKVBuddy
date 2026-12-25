import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { execFileSync } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join,dirname,resolve } from 'node:path';
import { PNG } from 'pngjs';
import { AgentRun } from '../src/engine.mjs';
import { requestCloudImage } from '../src/cloud-images.mjs';
import { Provider } from '../src/provider.mjs';
import { Pool, serviceRoot } from '../src/runtime.mjs';
import { imageRoot } from '../src/poster-models.mjs';
import { pickVideoFrames } from '../src/video-references.mjs';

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

const ffmpeg = process.platform==='win32' ? 'ffmpeg.exe' : 'ffmpeg';
const ffPath = [join(serviceRoot,'runtime'),join(imageRoot,'media-tools')].map(dir=>join(dir,ffmpeg)).find(file=>existsSync(file));
const canConvert=Boolean(ffPath);

test('keyframe selection favors complete subjects and diverse views without filling from unclear or identical shots',()=>{
  const times=[0,1,2,3,4,5,6,7];
  const views=times.map(i=>({frame:i+1,angle:'角度'+i,whole:true,relevant:true,clear:true}));
  const gray=Buffer.concat(times.map(i=>Buffer.alloc(1024,i*20)));
  assert.equal(pickVideoFrames(views,times,gray).length,6);
  views[0].clear=false;
  views[1].relevant=false;
  views[2].whole=false;
  views[3].angle=views[4].angle;
  gray.fill(100,6*1024,7*1024);
  assert.deepEqual(pickVideoFrames(views,times,gray).map(p=>p.i),[3,5,7,2]);
  assert.equal(pickVideoFrames(views,times,Buffer.alloc(gray.length)).length,1);
  assert.throws(()=>pickVideoFrames(views.slice(0,2),times,gray),/未找到清晰/);
});

test('video uses loopback vision then a live one-time approval before one edits request', {skip:!canConvert},async t=>{
  const {root,requests,command}=await fixture(t);
  const file=join(root,'private-video.mp4');
  execFileSync(ffPath,['-v','error','-f','lavfi','-i','testsrc2=size=240x320:rate=24:duration=3',
    '-f','lavfi','-i','anullsrc=d=3','-metadata','title=private-test-title',file]);
  let analyses=0;
  const local=createServer(async(req,res)=>{
    const parts=[];
    for await(const part of req) parts.push(part);
    const data=JSON.parse(Buffer.concat(parts));
    analyses++;
    assert.equal(req.url,'/v1/chat/completions');
    assert.equal(req.headers.authorization,'Bearer vision-only');
    const images=data.messages.at(-1).content.slice(1);
    assert.equal(images.length,6);
    assert.ok(images.every(x=>x.image_url.url.startsWith('data:image/jpeg;base64,')));
    const analysis={subject:'蓝色机身',views:[4,2,1].map(frame=>({frame,angle:'角度'+frame,clear:true,relevant:true,whole:true}))};
    res.end(JSON.stringify({choices:[{message:{content:JSON.stringify(analysis)},finish_reason:'stop'}]}));
  });
  await new Promise(done=>local.listen(0,'127.0.0.1',done));
  t.after(()=>{local.closeAllConnections(); local.close();});
  const edge={protocol:'chat',baseUrl:'http://127.0.0.1:'+local.address().port+'/v1',
    model:'qwen4',executionLocation:'edge',supportsVision:true,apiKey:'vision-only'};
  const input={...command,media:{kind:'video',cloud:true},sourceMode:'files',selectedFiles:[file],
    confirmImageUpload:true,routing:{...command.routing,edge}};
  const runVideo=async(allow,opts={})=>{
    let dialog;
    const job=new AgentRun({...structuredClone(input),...opts},root,e=>{
      if(e.type!=='tool.confirm')return;
      assert.equal(requests.length,0);
      dialog=e.payload;
      job.extensions.decide('stale-request',true);
      assert.equal(job.extensions.pending.requestId,dialog.requestId);
      job.extensions.decide(dialog.requestId,allow);
    });
    const state=await job.execute();
    assert.equal(existsSync(join(root,state.id,'media-work')),false);
    return {state,dialog};
  };
  const remote=await runVideo(true,{routing:{...input.routing,edge:{...edge,baseUrl:'https://example.invalid/v1'}}});
  assert.match(remote.state.error,/本机 Qwen4/);
  assert.equal(analyses,0);
  const blocked=await runVideo(true,{routing:{...input.routing,sensitiveWords:['蓝色机身']}});
  assert.equal(blocked.state.privateData,true);
  assert.equal(blocked.dialog,undefined);
  const cancelled=await runVideo(false);
  assert.equal(cancelled.state.status,'cancelled',cancelled.state.error);
  assert.equal(requests.length,0);
  const {state,dialog}=await runVideo(true);
  assert.equal(state.status,'completed',state.error);
  assert.equal(analyses,3);
  assert.equal(requests.length,1);
  assert.equal(dialog.name,'image.videoFrames');
  assert.deepEqual(dialog.frames.map(f=>f.seconds),[1.75,0.75,0.25]);
  assert.equal(requests[0].path,'/v1/images/edits');
  assert.equal(requests[0].headers.authorization,'Bearer test-credential');
  const {raw,headers}=requests[0];
  const form=await new Response(raw,{headers}).formData();
  assert.equal(form.get('prompt').replaceAll('\r\n','\n'),dialog.prompt);
  assert.match(dialog.prompt,/蓝色机身/);
  assert.ok(dialog.prompt.includes(command.question));
  assert.equal(form.get('n'),'1');
  assert.deepEqual(form.getAll('image[]').map(f=>f.type),['image/png','image/png','image/png']);
  assert.ok(!raw.includes('private-video')&&!raw.includes('private-test-title')&&!raw.includes('vision-only'));
  assert.deepEqual(await readFile(state.deliverables[0].path),png);
  for(const name of ['run.json','events.jsonl']){
    const log=await readFile(join(root,state.id,name),'utf8');
    assert.ok(!log.includes(dialog.frames[0].preview)&&!log.includes('vision-only'));
  }
});
test('cloud edits send all six sanitized references in order, then only the previous result',
  {skip:!canConvert},async t=>{
  const {run,requests,root}=await fixture(t);
  const selectedFiles=[];
  for (let i=0;i<6;i++) {
    const path=join(root,'private-'+(6-i)+'.png');
    await writeFile(path,PNG.sync.write({width:1,height:1,data:Buffer.from([20+i,50,120,255])}));
    selectedFiles.push(path);
  }
  const args={sourceMode:'files',selectedFiles,media:{kind:'image',cloud:true},confirmImageUpload:true};
  const first=await run(args);
  assert.equal(first.status,'completed',first.error);
  assert.equal(first.traces[0].input.referenceCount,6);
  assert.equal(requests.length,1);
  const {path,headers,raw}=requests[0];
  assert.equal(path,'/v1/images/edits');
  assert.ok(!raw.includes('private-'));
  const form=await new Response(raw,{headers}).formData();
  assert.equal(form.get('n'),'1');
  assert.equal(form.get('image'),null);
  const files=form.getAll('image[]');
  assert.equal(files.length,6);
  let total=0;
  for (const [index,file] of files.entries()) {
    assert.equal(file.name,'input-'+(index+1)+'.png');
    assert.equal(file.type,'image/png');
    assert.equal(PNG.sync.read(Buffer.from(await file.arrayBuffer())).data[0],20+index);
    total+=file.size;
  }
  assert.equal(first.traces[0].input.referenceBytes,total);
  const second=await run({...args,media:{...args.media,previous:true},mediaParent:first,parentRunId:first.id,conversationId:first.id});
  assert.equal(second.status,'completed',second.error);
  assert.equal(second.traces[0].input.referenceCount,1);
  assert.equal(requests.length,2);
  assert.ok(requests[1].raw.includes('name="image";'));
  assert.ok(!requests[1].raw.includes('image[]'));
  assert.ok(requests[1].raw.includes(png));
  const broken=join(root,'broken.png');
  await writeFile(broken,'invalid');
  const rejected=await run({...args,selectedFiles:[selectedFiles[0],broken]});
  assert.match(rejected.error,/格式不匹配/);
  assert.equal(requests.length,2);
});

test('multiple references cannot bypass confirmation, count, privacy or format checks',async t=>{
  const {run,requests}=await fixture(t);
  const args={sourceMode:'files',selectedFiles:['a.png','b.jpg'],media:{kind:'image',cloud:true},confirmImageUpload:true};
  assert.match((await run({...args,confirmImageUpload:false})).error,/确认/);
  assert.match((await run({...args,selectedFiles:Array.from({length:7},(_,i)=>i+'.png')})).error,/6 张/);
  assert.match((await run({...args,selectedFiles:['a.mp4','b.jpg']})).error,/JPG/);
  const sensitive=await run({...args,selectedFiles:['a.png','银行流水.png']});
  assert.equal(sensitive.privateData,true);
  assert.equal(requests.length,0);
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
