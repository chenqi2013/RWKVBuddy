import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtemp,writeFile,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {PNG} from 'pngjs';
import {imageIntent,imageModel,planTextImage,posterFields,retryModel} from '../src/image-planner.mjs';

const models=['mage','flux','qwen'].map(id=>({id}));
test('automatic visual retry changes the model only for supported unpinned cases',()=>{
  const plan={kind:'photo',model:'mage'};
  assert.equal(retryModel(plan,'auto',models),'flux');
  assert.equal(retryModel(plan,'mage',models),'mage');
  assert.equal(retryModel(plan,'auto',[models[0]]),'mage');
  assert.equal(retryModel({model:'qwen',kind:'layout'},'auto',models),'qwen');
});
const brief='一张手机宣传海报。顶部产品名称与营销标语，倾斜45度，主体占55%，下方标价格、芯片及三个核心卖点。';
const details='产品名：星曜 X1；标语：光影随行；售价：¥2999；芯片：星芯 A1；卖点：高清影像、轻薄机身、持久续航';
function mock(question,replies=[],pendingBrief,media={}){
  const edge={protocol:'chat',baseUrl:'http://127.0.0.1:8041/v1'};
  const provider={generate:async()=>{if(!replies.length)throw Error('offline');return replies.shift();}};
  return {state:{question,media,warnings:[]},command:{mediaParent:{artwork:{pendingBrief}}},
    signal:new AbortController().signal,router:{edge,select:()=>({config:edge,provider,location:'edge'}),execute:(_,fn)=>fn()},
    trace:(_r,_k,_n,_i,fn)=>fn(()=>{})};
}

test('automatic model routing honors overrides and falls back only to installed presets',()=>{
  for(const [q,expected] of [['一张雪山照片','mage'],['绘制一幅水彩插画','flux'],['中文海报','qwen'],[brief,'qwen'],['只生成无字海报','mage']]){
    assert.equal(imageModel(imageIntent(q),'auto',models),expected);
    assert.equal(imageModel(imageIntent(q),'flux',models),'flux');
    assert.equal(imageModel(imageIntent(q),'auto',[models[0]]),'mage');
  }
});
test('layout percentages, instruction labels and invented product data cannot become ad copy',()=>{
  const {content,missing}=posterFields(brief,{copy:{title:'产品名称',tagline:'营销标语',spec:'芯片',price:'55',points:['自创卖点']}});
  assert.equal(missing.length,5);
  assert.deepEqual(content,{title:'',price:'',spec:'',tagline:'',points:[]});
  assert.equal(posterFields(brief,{copy:{price:'45'}}).content.price,'');
  assert.equal(posterFields(brief+details,{copy:{price:'55%'}}).content.price,'¥2999');
});
test('pending poster uses original composition with supplied fields and exact price',async()=>{
  const r=mock(brief,[{kind:'layout',prompt:'draft',copy:{price:'¥9999'}}]);
  assert.equal(await planTextImage(r,models),null);
  assert.equal(r.state.status,'pending');
  assert.match(r.state.clarification,/售价/);
  const next=mock(details,[],r.state.artwork.pendingBrief);
  const plan=await planTextImage(next,models);
  assert.equal(plan.model,'qwen');
  assert.match(plan.prompt,/手机/);
  assert.doesNotMatch(plan.prompt,/星曜|光影随行|2999/);
  assert.equal(plan.variants[0].price,'¥2999');
  assert.equal(plan.variants[0].points.length,3);
  const skip=await planTextImage(mock('只生成无字主图',[],brief),models);
  assert.equal(skip.kind,'photo');
  assert.ok(!skip.variants);
});
test('exact user data and the same visual are reused across localized posters',async()=>{
  const primary={kind:'layout',prompt:'含文字',visual:'蓝色手机'};
  const q=brief+details+'。中文、英文';
  const plan=await planTextImage(mock(q,[primary,{en:{tagline:'Chase light',points:['Camera','Slim','Battery']}}]),models);
  assert.deepEqual(plan.variants.map(v=>v.lang),['zh','en']);
  assert.equal(plan.variants[1].spec,'星芯 A1');
  assert.equal(plan.variants[1].price,plan.variants[0].price);
  assert.equal(plan.variants[1].tagline,'Chase light');
  assert.match(plan.prompt,/蓝色手机/);
  const bad=mock(q,[primary,{en:{tagline:'Sale 99%',points:['A','B','C']}}]);
  assert.equal(await planTextImage(bad,models),null);
  assert.match(bad.state.clarification,/翻译/);
});
test('disabled, unavailable or nonlocal planners keep the original ordinary prompt',async()=>{
  const q='拍摄一只猫';
  const raw=mock(q,[],null,{optimizePrompt:false,posterModel:'qwen'});
  raw.router.select=()=>assert.fail('disabled planner invoked');
  assert.equal((await planTextImage(raw,models)).model,'qwen');
  const offline=mock(q);
  assert.equal((await planTextImage(offline,models)).prompt,q);
  assert.equal(offline.state.warnings.length,1);
  const remote=mock(q);
  remote.router.edge.baseUrl='https://example.com/v1';
  remote.router.select=()=>assert.fail('remote planner invoked');
  assert.equal((await planTextImage(remote,models)).prompt,q);
});

test('Windows renderer exports separate localized images and one shared sheet',{skip:process.platform!=='win32'},async t=>{
  const cwd=await mkdtemp(join(tmpdir(),'buddy-poster-layout-'));
  t.after(()=>rm(cwd,{force:true,recursive:true}));
  const art=new PNG({width:576,height:768});
  art.data.fill(180);
  for(let i=3;i<art.data.length;i+=4)art.data[i]=255;
  await writeFile(join(cwd,'art.png'),PNG.sync.write(art));
  const {content}=posterFields(details);
  const variants=[{...content,lang:'zh',label:'中文'},{...content,lang:'en',label:'英文',tagline:'Light',points:['Photo','Slim','Battery']}];
  await writeFile(join(cwd,'layout.json'),JSON.stringify({variants}));
  const script=fileURLToPath(new URL('../src/poster-layout.ps1',import.meta.url));
  execFileSync('powershell.exe',['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',script],{cwd,windowsHide:true,timeout:30000});
  const posters=await Promise.all(['poster-0','poster-1','sheet'].map(async name=>PNG.sync.read(await readFile(join(cwd,name+'.png')))));
  assert.equal(posters[0].width,1152);
  assert.equal(posters[0].height,1536);
  assert.notDeepEqual(posters[0].data,posters[1].data);
  assert.ok(posters[2].width>posters[0].width);
  for(const y of [491,998])assert.ok(posters[0].data[(y*1152+300)*4]>170);
});
