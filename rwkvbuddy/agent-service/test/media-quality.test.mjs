import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm,readFile,writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {chooseStrategy,planMedia,inspectResult,bestCandidate,verdict,qualitySummary} from '../src/media-quality.mjs';

test('manual choices and strict preservation constrain automatic creative routing',()=>{
  const auto={requested:'auto',video:true,studio:true,advice:'free'};
  for(const request of ['换背景，其他不要改动','做一张六面展示海报','悬浮构图，保留手机外观，不虚构不存在的细节','保持实拍外观，清晰展示logo'])
    assert.equal(chooseStrategy(request,auto),'product');
  assert.equal(chooseStrategy('改成漫画',{...auto,advice:'product'}),'free');
  assert.equal(chooseStrategy('精修产品，去掉贴纸',auto),'studio');
  assert.equal(chooseStrategy('手持手机点赞',{...auto,scene:true}),'studio');
  for(const requested of ['product','free','region','studio'])
    assert.equal(chooseStrategy('请将手机画成插画',{...auto,requested}),requested);
  assert.equal(chooseStrategy('摄影棚拍摄',{...auto,advice:'studio',studio:false}),'product');
});

test('media review never sends a photo to a nonlocal selection',async()=>{
  const signal=new AbortController().signal;
  const edge={protocol:'chat',baseUrl:'http://127.0.0.1:8041/v1'};
  let calls=0;
  const run={command:{},signal,state:{question:'处理图片',media:{editMode:'auto'}},router:{edge,
    select:async()=>({location:'edge',config:{...edge,baseUrl:'https://example.com/v1'}}),
    execute:async()=>{calls++;}}};
  const ff=()=>{calls++;};
  const plan=await planMedia(run,'',ff,{reference:'input.png'});
  assert.equal(plan.mode,'product');
  assert.equal(await inspectResult(run,'',ff,{images:['image.png']}),null);
  assert.equal(calls,0);
});

const fail={status:'fail',score:42,issues:['形状错误'],repair:'restore the original shape'};
const pass={status:'pass',score:92,issues:[]};
async function fixture(t,results,{compare=false,throwOnRetry=false,cancel=false}={}){
  const dir=await mkdtemp(join(tmpdir(),'buddy-review-'));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  const ctl=new AbortController();
  const run={command:{},signal:ctl.signal,state:{media:{compare}},trace:async(_r,_k,_n,_i,op)=>op()};
  const files=['art.png','background.png'],calls=[];
  const info=await bestCandidate(run,dir,{files,render:async repair=>{
    calls.push(repair);
    for(const file of files)await writeFile(join(dir,file),file+calls.length);
    if(calls.length===2&&throwOnRetry)throw Error('GPU unavailable');
    return {id:calls.length};
  },review:async()=>{
    if(cancel)ctl.abort();
    const value=results.shift();
    if(value instanceof Error)throw value;
    return verdict(value);
  }});
  for(const file of files)assert.equal(await readFile(join(dir,file),'utf8'),file+info.id);
  assert.equal(run.state.quality.selected,info.id);
  assert.equal(run.state.quality.attempts,calls.length);
  return {calls,id:info.id,summary:qualitySummary(run),quality:run.state.quality};
}

test('only a concrete defect retries, feedback reaches the second render, and the better output wins',async t=>{
  const fixed=await fixture(t,[fail,pass,pass]);
  assert.deepEqual(fixed.calls,['',fail.repair]);
  assert.equal(fixed.id,2);
  assert.match(fixed.summary,/采用第二版/);
  for(const second of [{...fail,score:2},new Error('vision offline'),null]){
    const kept=await fixture(t,[fail,second]);
    assert.equal(kept.id,1);
    assert.match(kept.summary,/草稿待核对/);
  }
  assert.equal((await fixture(t,[fail],{throwOnRetry:true})).id,1);
});

test('unavailable, inconsistent or uncertain reviews do not trigger blind retries',async t=>{
  for(const first of [null,{},new Error('offline'),{...pass,issues:['不清楚']},{...fail,status:'uncertain'},pass]){
    const result=await fixture(t,[first,pass]);
    assert.deepEqual(result.calls,['']);
  }
  await assert.rejects(fixture(t,[fail],{cancel:true}));
});

test('best of two compares accepted scores but never swaps a pass for a failed candidate',async t=>{
  for(const [second,id] of [[{...pass,score:98},2],[pass,1],[{...fail,score:99},1]]){
    const result=await fixture(t,[pass,second],{compare:true});
    assert.equal(result.id,id);
    assert.equal(result.calls.length,2);
  }
});
