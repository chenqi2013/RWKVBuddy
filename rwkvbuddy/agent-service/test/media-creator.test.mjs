import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdir, mkdtemp, rm, writeFile, readFile} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir,homedir} from 'node:os';
import {execFileSync} from 'node:child_process';
import {artifact} from '../src/artifact-preview.mjs';
import {createMedia,isVideo,moments,cutPlan,probeVideo} from '../src/media-creator.mjs';
import {serviceRoot} from '../src/runtime.mjs';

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
        if(name.includes('Qwen-Image'))throw Error('未安装生图引擎');
        return op(()=>{});
      }});
    assert.equal(retry.status,'partial');
    assert.match(retry.error,/未安装生图引擎/);
    assert.deepEqual(retry.deliverables.map(f=>f.name),['视频原帧.png','智能封面.png']);
    assert.ok(retry.deliverables.every(f=>existsSync(f.path)));
    assert.ok(!existsSync(join(partialDirectory,'media-work')));
    await writeFile(cover.path,'modified');
    await assert.rejects(artifact(root,state,{fileId:cover.id}),/更改/);
  });
