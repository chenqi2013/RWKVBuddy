import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdir, mkdtemp, rm, writeFile, readFile} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir,homedir} from 'node:os';
import {execFileSync} from 'node:child_process';
import {posterModels,posterRequest,artworkRequest,studioModels,studioRequest,textImageRequest} from '../src/poster-models.mjs';
import {studioTimes,studioSelection,reviewIssues,presenterRequest,presenterPrompt,presenterIssues,consistentBrand} from '../src/commercial-studio.mjs';
import {artifact} from '../src/artifact-preview.mjs';
import {createServer} from 'node:http';
import {Provider} from '../src/provider.mjs';
import {Pool} from '../src/runtime.mjs';
import {imagePlan,withVisionRecovery,createMedia,isVideo,moments,cutPlan,probeVideo,inspectReference,noOverlay} from '../src/media-creator.mjs';
import {serviceRoot} from '../src/runtime.mjs';

test('reserve copy space and keep the real logo without adding new captions',()=>{
  for(const s of ['画面预留标题和卖点文字区域，但不要自己生成文字、水印或logo。','不要自己生成文字','不加字',
    '不要加字','保留手机的logo，预留标题区域','无字主图','no added text'])assert.ok(noOverlay(s),s);
  for(const s of ['不要改变手机外观，标题用白色','添加标题和副标题','保留手机的logo'])assert.equal(noOverlay(s),false,s);
});

test('short product clips sample more angles without exceeding the vision input limit',()=>{
  assert.equal(moments(7.13,true).length,7);
  assert.equal(moments(7.13).length,4);
  assert.equal(moments(60,true).length,10);
  assert.deepEqual(moments(.3,true),[.15]);
});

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
    // Multi-view protection must win even when the vision model asks for a redraw.
    const boardDir=join(root,'views');
    await mkdir(boardDir);
    const board={...state,question:'六面展示',media:{editMode:'product',cover:true,poster:true},deliverables:[],warnings:[]};
    const viewRouter={...router,select:async()=>({location:'edge',config:edge,provider:{
      generate:async()=>({summary:'实拍图',editImage:true,cover:1,views:[{frame:1,view:'背面',whole:true},{frame:2,view:'侧面'},{frame:99,view:'顶部'}]})
    }})};
    await createMedia({state:board,router:viewRouter,command:{},directory:boardDir,
      signal:new AbortController().signal,event:()=>{},trace:async(_r,_k,name,_i,op)=>{
        if(name.includes('识别完整产品轮廓'))throw Error('未安装抠图模型');
        const out=await op(()=>{});
        assert.notEqual(out,undefined,name);
        return out;
      }});
    assert.equal(board.status,'completed',board.error);
    assert.equal(board.artwork.mode,'views');
    assert.match(board.warnings[0],/采用未裁切实拍帧/);
    assert.ok(board.artwork.missing.includes('顶部'));
    assert.ok(board.artwork.views.every(v=>v.id<=moments(8,true).length&&!v.cut));
    assert.deepEqual(board.deliverables.map(d=>d.name),['视频原帧.png','产品海报.png','智能封面.png']);
    // A failed segmentation must not turn fragments into the advertised product.
    const intactDir=join(root,'intact');
    await mkdir(intactDir);
    const intact={...state,question:'手机海报，不要自己生成文字',media:{editMode:'product',cover:true,poster:true},deliverables:[],warnings:[]};
    await createMedia({state:intact,router:viewRouter,command:{},directory:intactDir,
      signal:new AbortController().signal,event:()=>{},trace:async(_r,_k,name,_i,op)=>{
        if(name.startsWith('核对产品轮廓'))return {box:null,checked:5};
        return op(()=>{});
      }});
    assert.equal(intact.status,'completed',intact.error);
    assert.match(intact.answer,/保留原始画面/);
    assert.deepEqual(intact.deliverables.map(d=>d.name),['视频原帧.png','智能封面.png','产品海报.png']);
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

test('presenter requests keep the grip, gesture and logo in the prompt and review',()=>{
  const q='需要拿这个手机做宣传海报图，一个明星拿着这个手机，大拇指点赞宣传这个手机。这个手机上的logo需要清晰的显示。';
  const scene=presenterRequest(q);
  assert.equal(scene.thumbs,true);
  assert.equal(scene.logo,true);
  const shots=[1,2,3].map(frame=>({frame,time:frame,view:'背面',sameProduct:true,whole:true,
    clear:true,cover:frame===1,logoClear:frame>1,printed:'SAMPLE'}));
  const {refs}=studioSelection(shots,q,scene);
  assert.deepEqual(refs.map(s=>s.frame),[2]);
  assert.equal(consistentBrand(shots,refs[0]),'SAMPLE');
  assert.equal(consistentBrand(shots.slice(0,2),refs[0]),'');
  const prompt=presenterPrompt(scene,{brand:'SAMPLE',logoSide:'left'});
  assert.match(prompt,/right edge only/);
  assert.match(prompt,/holds the single product/);
  assert.match(prompt,/thumbs-up/);
  assert.match(prompt,/logo "SAMPLE"/);
  assert.doesNotMatch(prompt,/无人|remove.*fingers/i);
  assert.equal(presenterIssues(scene,{}).length,3);
  const ok={holding:true,thumbsUp:true,logoClear:true,printed:'SAMPLE'};
  assert.deepEqual(presenterIssues(scene,ok),[]);
  assert.match(presenterIssues(scene,{...ok,thumbsUp:false})[0],/拇指/);
  assert.match(presenterIssues(scene,{...ok,printed:'unknown'})[0],/Logo/);
});

test('product-only and analysis prompts do not invite a presenter',()=>{
  for(const q of ['去掉手持的模特，只保留手机','不要出现明星拿着手机','只换背景，保留手持的模特',
    '六面海报，保留 logo','分析视频里明星拿着的手机','给这款手机写一段明星代言文案'])
    assert.equal(presenterRequest(q),null,q);
  assert.equal(presenterRequest('模特手持手机，不要点赞').thumbs,false);
  assert.equal(presenterRequest('A celebrity holding this phone, thumbs up').thumbs,true);
});

test('studio keeps opposite sides separate, rejects unrelated images and handles uncertain reviews',()=>{
  assert.equal(studioTimes(11.6).length,18);
  assert.equal(studioTimes(150).length,18);
  const shots=['背面','正面','背面','侧面','侧面','底部'].map((view,i)=>({
    frame:i+1,time:i*.6,view,whole:true,sameProduct:i!==5,clear:true
  }));
  const {refs,extra,missing}=studioSelection(shots,'六面海报');
  assert.deepEqual(refs.map(v=>v.frame),[1,3]);
  assert.deepEqual(extra.map(v=>v.frame),[2,4]);
  assert.deepEqual(missing,['左侧','右侧','顶部','底部']);
  assert.equal(studioSelection(shots,'做封面').extra.length,0);
  assert.throws(()=>studioSelection([],''),/全景/);
  assert.ok(reviewIssues({matches:true,issues:[]}).length);
  assert.deepEqual(reviewIssues({matches:true,issues:['镜头位置错误']}),['镜头位置错误']);
  assert.deepEqual(reviewIssues({shape:'ok',components:'ok',logo:'ok',surface:'ok',clean:'ok',matches:true,issues:[]}),[]);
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
  assert.match(fast.text,/无商品，无字，无人/);
  const raw=textImageRequest('人物手持手机，显示标题',{},1,root);
  assert.equal(raw.text,'人物手持手机，显示标题');
  assert.equal(raw.info.modelId,'mage');
  assert.deepEqual([raw.info.width,raw.info.height],[576,768]);
  assert.ok(!raw.args.includes('--ref-image'));
  assert.equal(raw.args[raw.args.indexOf('-o')+1],'art.png');
  const wideImage=textImageRequest('<lora:invalid:1>',{posterModel:'flux',aspectRatio:'4:3',posterDetail:true},1,root);
  assert.equal(wideImage.info.modelId,'flux');
  assert.deepEqual([wideImage.info.width,wideImage.info.height],[1024,768]);
  assert.doesNotMatch(wideImage.text,/</);
  const square=textImageRequest('sky',{posterModel:'qwen',aspectRatio:'1:1'},1,root);
  assert.match(square.text,/^sky <lora:/);
  assert.equal(square.info.width,square.info.height);
  assert.throws(()=>textImageRequest('   ',{},1,root),/画面描述/);
  assert.throws(()=>textImageRequest('sky',{aspectRatio:'42:1'},1,root),/比例/);
  assert.throws(()=>textImageRequest('sky',{posterModel:'../../model'},1,root),/不可用/);
  await install(['mage_flow_edit_turbo_bf16.safetensors']);
  assert.deepEqual(studioModels(root).map(p=>p.id),['flux']);
  await install(['mmproj-Qwen3VL-4B-Instruct-F16.gguf']);
  assert.deepEqual(studioModels(root).map(p=>p.id),['flux','mage-edit']);
  assert.equal(studioRequest('test',{},1,42,root).info.modelId,'flux');
  const studio=studioRequest('<lora:test:1>',{studioModel:'mage-edit'},2,42,root);
  assert.equal(studio.args.filter(a=>a==='--ref-image').length,2);
  assert.ok(studio.args.includes('--llm_vision'));
  assert.doesNotMatch(studio.text,/</);
  assert.throws(()=>studioRequest('test',{studioModel:'../../file'},1,42,root));
  assert.throws(()=>studioRequest('test',{},7,42,root));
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
