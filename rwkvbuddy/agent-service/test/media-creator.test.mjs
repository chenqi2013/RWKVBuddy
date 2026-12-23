import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdir, mkdtemp, rm, writeFile, readFile} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir,homedir} from 'node:os';
import {execFileSync} from 'node:child_process';
import {posterModels,posterRequest,artworkRequest} from '../src/poster-models.mjs';
import {artifact} from '../src/artifact-preview.mjs';
import {createServer} from 'node:http';
import {Provider} from '../src/provider.mjs';
import {Pool} from '../src/runtime.mjs';
import {imagePlan,withVisionRecovery,createMedia,isVideo,moments,cutPlan,probeVideo,inspectReference} from '../src/media-creator.mjs';
import {serviceRoot} from '../src/runtime.mjs';

test('photo input is local, single and validated independently of OCR',async t=>{
  const root=await mkdtemp(join(tmpdir(),'buddy-reference-'));
  t.after(()=>rm(root,{recursive:true,force:true}));
  for(const [ext,header,format] of [
    ['JPEG','ffd8ffe0','jpeg'],['jpg','ffd8ffe0','jpeg'],['PNG','89504e470d0a1a0a','png'],
    ['webp','524946460000000057454250','webp'],
  ]){
    const file=join(root,'photo.'+ext);
    await writeFile(file,Buffer.from(header,'hex'));
    assert.equal((await inspectReference(file)).format,format);
    await writeFile(file,'not a picture');
    await assert.rejects(inspectReference(file),/格式不匹配/);
  }
  await assert.rejects(inspectReference('//server/test.png'),/本机/);
  await assert.rejects(inspectReference('test.txt'),/本机/);
  const state={sourceMode:'files',selectedFiles:['a.png','b.png']};
  await assert.rejects(createMedia({state,router:{mode:'edge',edge:{protocol:'native'}}}),/一次/);
});

test('media plans are bounded, chronological and do not duplicate footage',()=>{
  for(const duration of [.5,5,8,12,15,16.3,32,64,700]){
    const times=moments(duration);
    assert.ok(times.length<=10 && times.every(t=>t>=0 && t<duration));
    for(const seconds of [6,10,15,30,60]){
      const segments=cutPlan(duration,seconds,times,[8,3,3,0,1,42]);
      const total=segments.reduce((n,s)=>n+s.end-s.start,0);
      assert.ok(Math.abs(total-Math.min(duration,seconds))<.01);
      segments.forEach(({start,end},i)=>{
        assert.ok(start>=0 && end<=duration && end>start);
        if(i)assert.ok(start>=segments[i-1].end);
      });
    }
  }
  assert.notDeepEqual(cutPlan(60,10,moments(60),[4]),cutPlan(60,10,moments(60),[1]));
});

test('video creator rejects generic files, remote routes and UNC sources',async()=>{
  assert.ok(isVideo('演示.MOV'));
  await assert.rejects(probeVideo('a.docx'),/本机/);
  await assert.rejects(probeVideo('\\\\server\\example.mp4'),/本机/);
  await assert.rejects(createMedia({state:{},router:{mode:'cloud'}}),/本机/);
  await assert.rejects(createMedia({state:{},router:{mode:'edge',edge:{baseUrl:'http://192.168.0.1'}}}),/本机/);
});

const exe=process.platform==='win32'?'ffmpeg.exe':'ffmpeg';
const ff=[join(serviceRoot,'runtime',exe),join(process.env.RWKVBUDDY_IMAGE_DIR||join(homedir(),'QwenImage'),'media-tools',exe)].find(f=>existsSync(f));
test('local pipeline samples a silent portrait clip, previews the original and cleans temporary files',
  {skip:!ff||process.platform!=='win32'},async t=>{
    const root=await mkdtemp(join(tmpdir(),'视频创作-'));
    t.after(()=>rm(root,{recursive:true,force:true}));
    const file=join(root,'竖屏 素材.mp4');
    execFileSync(ff,['-v','error','-f','lavfi','-i','testsrc2=size=240x320:rate=24:duration=8','-an',file]);
    const id='12345678-9012-3456-7890-123456789012';
    const directory=join(root,id);
    await mkdir(directory);
    const state={id,question:'制作封面',sourceMode:'files',selectedFiles:[file],media:{clip:true,seconds:6,cover:true},deliverables:[]};
    const edge={baseUrl:'http://127.0.0.1:8041/v1',protocol:'chat',model:'qwen4',supportsVision:true};
    const provider={generate:async(_p,_h,_s,_d,{images})=>{
      assert.equal(images.length,4);
      assert.ok(images.every(x=>x.startsWith('data:image/jpeg;base64,')));
      return {summary:'测试画面',title:'100% 测试',tagline:'测试文字',ranked:[3,2],cover:2};
    }};
    const router={mode:'edge',edge,select:async()=>({location:'edge',config:edge,provider}),execute:(_s,op)=>op()};
    const events=[];
    await createMedia({state,router,command:{},directory,signal:new AbortController().signal,
      trace:(_r,_k,_n,_i,op)=>op(()=>{}),event:(type,payload)=>events.push([type,payload])});
    assert.equal(state.status,'completed',state.error);
    assert.ok(!JSON.stringify(events).includes('base64'));
    assert.ok(!existsSync(join(directory,'media-work')));
    assert.equal(state.deliverables.length,3);
    const [source,cover,video]=state.deliverables;
    const preview=await artifact(root,state,{fileId:cover.id});
    assert.equal(preview.sourceImage,source.path);
    const data=await readFile(preview.image);
    assert.equal(data.readUInt32BE(16),720);
    assert.equal(data.readUInt32BE(20),1280);
    const result=await probeVideo((await artifact(root,state,{fileId:video.id})).video);
    assert.ok(Math.abs(result.duration-6)<.1);
    assert.equal(result.audio,false);
    // Simulate a failed local image engine after the cover has already been published.
    const partialDirectory=join(root,'retry');
    await mkdir(partialDirectory);
    const retry={...state,media:{cover:true,poster:true,clip:false},deliverables:[]};
    await createMedia({state:retry,router,command:{},directory:partialDirectory,
      signal:new AbortController().signal,event:()=>{},trace:async(_r,_k,name,_i,op)=>{
        if(name.startsWith('产品海报'))throw Error('未安装生图引擎');
        return op(()=>{});
      }});
    assert.equal(retry.status,'partial');
    assert.match(retry.error,/未安装生图引擎/);
    assert.deepEqual(retry.deliverables.map(f=>f.name),['视频原帧.png','智能封面.png']);
    assert.ok(retry.deliverables.every(f=>existsSync(f.path)));
    assert.ok(!existsSync(join(partialDirectory,'media-work')));
    // The uncaptioned reference should be reused verbatim for copy-only edits.
    const art={...source,name:'创意主图.png',path:join(directory,'outputs','创意主图.png')};
    await writeFile(art.path,await readFile(source.path));
    const parent={id,artwork:{mode:'redraw',cover:2,title:'旧标题',tagline:'原副标题'},deliverables:[source,art]};
    const next={...state,question:'只改标题，图片不变',media:{cover:true,poster:true},deliverables:[]};
    const nextDir=join(root,'next');
    await mkdir(nextDir);
    provider.generate=async(_p,_h,_s,_d,{images})=>{
      assert.equal(images.length,5);
      return {summary:'测试画面',title:'新标题',tagline:'无关内容',cover:1,editImage:true};
    };
    await createMedia({state:next,router,command:{mediaParent:parent},directory:nextDir,
      signal:new AbortController().signal,event:()=>{},trace:(_r,_k,_n,_i,op)=>op(()=>{})});
    assert.equal(next.status,'completed',next.error);
    assert.equal(next.artwork.title,'新标题');
    assert.equal(next.artwork.tagline,'原副标题');
    assert.equal(next.artwork.cover,2);
    assert.equal(next.deliverables.find(f=>f.name===art.name).hash,art.hash);
    assert.ok(next.deliverables.some(f=>f.name==='产品海报.png'));
    await writeFile(cover.path,'modified');
    await assert.rejects(artifact(root,state,{fileId:cover.id}),/更改/);
  });

test('poster selection finds complete presets only and never accepts user flags',async t=>{
  const root=await mkdtemp(join(tmpdir(),'poster-presets-'));
  t.after(()=>rm(root,{recursive:true,force:true}));
  await mkdir(join(root,'models'));
  const install=names=>Promise.all(names.map(name=>writeFile(join(root,'models',name),'test')));
  assert.deepEqual(posterModels(root),[]);
  await install(['qwen-image-2512-Q4_K_M.gguf','Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf',
    'qwen_image_vae.safetensors','Qwen-Image-2512-Lightning-4steps-V1.0-bf16.safetensors','mage_flow_turbo_q8_0.gguf']);
  assert.throws(()=>artworkRequest('sky',{},1,root),/FLUX/);
  const original=posterRequest('sky',{},1,root);
  assert.equal(original.info.modelId,'qwen');
  assert.equal(original.info.width,768);
  assert.ok(original.args.includes('--flow-shift'));
  assert.match(original.text,/<lora:/);
  await install(['mage_flow_vae_bf16.safetensors','Qwen3VL-4B-Instruct-Q4_K_M.gguf',
    'full_encoder_small_decoder.safetensors','flux-2-klein-4b-Q8_0.gguf','Qwen3-4B-Q4_K_M.gguf']);
  const fast=posterRequest('<lora:invalid:1>',{},2,root);
  assert.equal(fast.info.modelId,'mage');
  assert.equal(fast.info.width,576);
  assert.equal(fast.info.height,768);
  assert.doesNotMatch(fast.text,/</);
  assert.ok(!fast.args.includes('--flow-shift'));
  const manual=posterRequest('sky',{posterModel:'flux',posterDetail:true},3,root);
  assert.equal(manual.info.modelId,'flux');
  assert.equal(manual.info.width,768);
  assert.equal(manual.info.height,1024);
  const edit=artworkRequest('<lora:invalid:1>',{posterModel:'mage',posterDetail:true},5,root);
  assert.equal(edit.info.modelId,'flux');
  assert.equal(edit.info.width,1024);
  assert.equal(edit.args[edit.args.indexOf('--ref-image')+1],'reference.png');
  const hd=artworkRequest('Change background',{posterDetail:true},5,root,{width:300,height:400});
  assert.deepEqual([hd.info.width,hd.info.height],[768,1024]);
  const wide=artworkRequest('Change color',{},6,root,{width:1920,height:1080});
  assert.deepEqual([wide.info.width,wide.info.height],[768,432]);
  assert.throws(()=>artworkRequest('test',{},7,root,{width:1,height:500}),/宽高比/);
  assert.doesNotMatch(edit.text,/</);
  assert.throws(()=>posterRequest('sky',{posterModel:'../../model'},4,root),/不可用/);
});

test('Qwen4 video recovery waits for the same model and retries only the vision call once',async t=>{
  const calls=[],tasks=[];
  let probes=0;
  const server=createServer(async(req,res)=>{
    if(req.url==='/ready'){
      assert.equal(req.headers.authorization,'Bearer local-test');
      if(++probes===1){res.writeHead(503);res.end();return;}
      res.end(JSON.stringify({status:'ready',model:'qwen4-35b-a3b'}));
      return;
    }
    let body='';for await(const chunk of req)body+=chunk;
    calls.push(JSON.parse(body).messages);
    res.writeHead(200,{'content-type':'text/event-stream'});
    const chunk=calls.length===1?{error:{code:'device_lost',message:'local-test'}}:
      {choices:[{delta:{content:'{"summary":"ok"}'},finish_reason:'stop'}]};
    res.end('data: '+JSON.stringify(chunk)+'\n\ndata: [DONE]\n\n');
  });
  await new Promise(done=>server.listen(0,'127.0.0.1',done));
  t.after(()=>{server.closeAllConnections();server.close();});
  const config={protocol:'chat',model:'qwen4-35b-a3b',apiKey:'local-test',
    baseUrl:`http://127.0.0.1:${server.address().port}/v1`};
  const provider=new Provider(config,new Pool(1));
  const signal=new AbortController().signal;
  const run={signal,trace:async(r,k,n,i,op)=>{tasks.push(n);return op();}};
  const result=await withVisionRecovery(run,config,()=>provider.generate('视频分析',{},signal,()=>{},
    {images:['data:image/jpeg;base64,AA=='],jsonOutput:true}));
  assert.equal(result.summary,'ok');
  assert.equal(calls.length,2);
  assert.deepEqual(calls[0],calls[1]);
  assert.equal(probes,2);
  assert.equal(tasks.length,1);
});

test('video recovery skips healthy generic failures, cancellation, out of memory and cloud calls',async t=>{
  let probes=0;
  const server=createServer((req,res)=>{
    probes++;res.end(JSON.stringify({status:'ready',model:'qwen4-35b-a3b'}));
  });
  await new Promise(done=>server.listen(0,'127.0.0.1',done));
  t.after(()=>{server.closeAllConnections();server.close();});
  const config={model:'qwen4-35b-a3b',baseUrl:`http://127.0.0.1:${server.address().port}/v1`};
  for(const [code,cloud,cancel] of [['MODEL_SERVER_ERROR'],['MODEL_DEVICE_LOST',true],['MODEL_OUT_OF_MEMORY'],['MODEL_DEVICE_LOST',false,true],['MODEL_DEVICE_LOST']]){
    let calls=0;
    const controller=new AbortController();
    if(cancel)setTimeout(()=>controller.abort(),20);
    await assert.rejects(withVisionRecovery({signal:controller.signal},{...config,executionLocation:cloud?'cloud':'edge'},async()=>{
      calls++;throw Object.assign(Error('test'),{code});
    }),e=>cancel?e.name==='AbortError':e.code===code);
    assert.equal(calls,code==='MODEL_DEVICE_LOST'&&!cancel&&!cloud?2:1);
  }
  assert.equal(probes,2);
});

test('visual changes redraw the subject, preserve earlier style and distinguish copy edits and reset',()=>{
  assert.equal(imagePlan('分析视频，制作海报',{}).mode,'frame');
  const first=imagePlan('需要漫画风的图片',{});
  assert.equal(first.mode,'redraw');
  assert.match(first.prompt,/comic book/i);
  const edit=imagePlan('把植物背景去掉',{editPrompt:'Keep the radio.'},first);
  assert.equal(edit.reuse,false);
  assert.equal(edit.style,first.style);
  assert.match(edit.prompt,/uninterrupted studio backdrop/);
  assert.match(edit.prompt,/Keep the radio/);
  assert.equal(imagePlan('只改标题为电波',{editImage:true},edit).reuse,true);
  assert.equal(imagePlan('恢复原图',{editImage:true},edit).mode,'frame');
  assert.equal(imagePlan('把植物背景去掉',{},null,['需要漫画风的图片']).style,first.style);
  assert.equal(imagePlan('改成水彩风',{style:'Watercolor'},edit).style,'Watercolor');
});
