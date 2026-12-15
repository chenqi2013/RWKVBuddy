import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm,readFile,writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {InferenceRouter,taskBrief,recoverableRouteError} from '../src/inference-routing.mjs';
import {RoutingMemory,routingFeatures} from '../src/routing-memory.mjs';
const edge={baseUrl:'http://localhost:8041/v1',model:'edge',concurrency:2};
const cloud={baseUrl:'https://cloud.example/v1',model:'cloud',executionLocation:'cloud'};
const routing={mode:'hybrid',edge,cloud,edgeHtml:edge};
const simple={task:'extract',difficulty:1,verification:false,correction:false,reason:'只需原文摘录'};

test('semantic assessment replaces file-count/byte thresholds and reuses parallel assessments for the same step',async()=>{
 let assessed=0;
 const router=new InferenceRouter(routing,{question:'摘录资料中的名称',fileCount:30,assess:async()=>{assessed++;return simple;}});
 const payload={question:'摘录资料中的名称',sourceTexts:['x'.repeat(25000)]};
 const results=await Promise.all(Array.from({length:4},()=>router.select('analysis',payload)));
 assert.ok(results.every(r=>r.location==='edge'&&r.decision.strategy==='semantic'));assert.equal(assessed,1);
 await router.select('analysis',{...payload,toolResults:[{irrelevant:'new tool output'}]});assert.equal(assessed,1);
});

test('follow-up assessments see bounded turns, separate branches and exclude history from OCR and layout',async()=>{
 const seen=[];
 const router=new InferenceRouter(routing,{assess:async brief=>{seen.push(brief);return simple;}});
 const payload={question:'按刚才的方法继续',previousTurn:{turns:[
  {question:'OLD_PRIVATE',answer:'早期对话'},
  {question:'先验算',answer:'单价37元'},
  {question:'修正数量',answer:'数量改为29。'+'明细'.repeat(2000)+'以此为准。'},
 ],discussion:[{content:'PRIVATE_DISCUSSION'}]}};
 await router.select('analysis',payload);
 await router.select('analysis',payload);
 assert.equal(seen.length,1);
 assert.equal(seen[0].recentTurns.length,2);
 assert.equal(seen[0].recentTurns[0].answer,'单价37元');
 assert.match(seen[0].recentTurns[1].answer,/^数量改为29。.*节选省略.*以此为准。$/);
 assert.ok(seen[0].recentTurns[1].answer.length<320);
 assert.ok(!JSON.stringify(seen).includes('PRIVATE'));
 assert.equal(payload.previousTurn.turns[2].answer.includes('节选省略'),false);
 await router.select('analysis',{...payload,previousTurn:{turns:[{question:'其他项目',answer:'另一条分支'}]}});
 assert.equal(seen[1].recentTurns[0].answer,'另一条分支');
 for(const stage of ['ocr','html']){
  await router.select(stage,payload);
  assert.equal(seen.at(-1).recentTurns,undefined);
 }
});

test('strict modes perform no semantic assessment and never cross execution boundaries',async()=>{
 let calls=0;
 for(const mode of ['edge','cloud']){
  const router=new InferenceRouter({...routing,mode},{assess:async()=>{calls++;throw Error('should not run');}});
  assert.equal((await router.select('analysis',{question:'很难的核对任务'})).location,mode);
  assert.equal(router.canUpgrade({location:'edge'},{code:'MODEL_INVALID_JSON'}),false);
 }
 assert.equal(calls,0);
});

test('failed or timed-out assessments are bounded, cached and visible instead of silently pretending to be semantic decisions',async()=>{
 const router=new InferenceRouter(routing,{assessmentTimeoutMs:10,assess:()=>new Promise(()=>{})});
 const start=Date.now();const first=await router.select('analysis',{});
 assert.equal(first.location,'cloud');assert.equal(first.decision.strategy,'fallback');
 assert.ok(Date.now()-start<1000);
 assert.equal((await router.select('analysis',{})).decision.strategy,'fallback');
 const controller=new AbortController();controller.abort();
 await assert.rejects(router.select('analysis',{}, {signal:controller.signal}));
});

test('similar-task outcomes persist without raw prompts or keys, and structural success cannot prove factual quality',async t=>{
 const root=await mkdtemp(join(tmpdir(),'buddy-routing-memory-'));t.after(()=>rm(root,{recursive:true,force:true}));
 const path=join(root,'memory.json');
 const payload={question:'PRIVATE_CUSTOMER_QUERY，计算合同差异'};
 const descriptor={stage:'analysis',task:'verify',features:routingFeatures(JSON.stringify(taskBrief('analysis',payload)))};
 const memory=new RoutingMemory(path);
 for(let i=0;i<6;i++)memory.add(descriptor,{...edge,apiKey:'PRIVATE_KEY'},{success:true,elapsedMs:500,conversationId:'conv'});
 const router=new InferenceRouter(routing,{memory:new RoutingMemory(path),assess:async()=>({...simple,task:'verify',difficulty:5,verification:true})});
 assert.equal((await router.select('analysis',payload)).location,'cloud','format success must not become factual correctness');
 const text=await readFile(path,'utf8');assert.ok(!text.includes('PRIVATE_CUSTOMER_QUERY'));assert.ok(!text.includes('PRIVATE_KEY'));
 const records=new RoutingMemory(path);records.correction('conv','analysis');
 assert.equal(records.lookup(descriptor,edge).passed,5);
 await writeFile(path,'corrupt JSON');assert.deepEqual(new RoutingMemory(path).rows,[]);
});

test('history and queue latency influence selection when both sides have sufficient evidence',async()=>{
 const memory=new RoutingMemory();const payload={question:'摘录原文名称'};
 const descriptor={stage:'analysis',task:'extract',features:routingFeatures(JSON.stringify(taskBrief('analysis',payload)))};
 for(let i=0;i<6;i++){
  memory.add(descriptor,edge,{success:true,elapsedMs:2000});
  memory.add(descriptor,cloud,{success:true,elapsedMs:1000});
 }
 const router=new InferenceRouter(routing,{memory,assess:async()=>simple});
 assert.equal((await router.select('analysis',payload)).location,'edge');
 router.active.edge=10;
 assert.equal((await router.select('analysis',payload)).location,'cloud');
 const failing=new RoutingMemory();
 for(let i=0;i<3;i++)failing.add(descriptor,edge,{success:false,elapsedMs:500});
 const bad=new InferenceRouter(routing,{memory:failing,assess:async()=>simple});
 assert.equal((await bad.select('analysis',payload)).location,'cloud');
});

test('explicit model capabilities and context windows constrain semantic choices',async()=>{
 const router=new InferenceRouter({...routing,edge:{...edge,supportsVision:false,contextWindowTokens:5000}},{assess:async()=>simple});
 assert.equal((await router.select('analysis',{sourceTexts:['x'.repeat(25000)]})).location,'cloud');
 assert.equal((await router.select('ocr',{images:['no image bytes sent to assessor']})).location,'cloud');
});

test('OCR and HTML assess their current step without repeating the parent financial audit',async()=>{
 const payload={question:'PARENT_AUDIT 核验合同发票流水并重新归因',member:{prompt:'必须交叉核验'},
  previousTurn:{answer:'上次结果'},sourceTexts:['PARENT_AUDIT'],answer:'已完成结论：收入120元。',images:['PRIVATE_IMAGE']};
 const seen=[];
 const router=new InferenceRouter(routing,{question:payload.question,assess:async brief=>{
  seen.push(brief);return {...simple,task:brief.stage==='ocr'?'ocr':'render'};
 }});
 for(const stage of ['ocr','html'])assert.equal((await router.select(stage,payload)).location,'edge');
 for(const brief of seen){
  assert.ok(!JSON.stringify(brief).includes('PARENT_AUDIT'));
  assert.ok(!JSON.stringify(brief).includes('PRIVATE_IMAGE'));
  assert.equal(brief.priorAnswer,false);assert.equal(brief.role,'');
 }
 assert.equal(seen[1].sample,payload.answer);
 assert.match(taskBrief('analysis',payload).question,/PARENT_AUDIT/);
});

test('connection failures can upgrade once, while auth, cancellation and strict modes cannot',()=>{
 for(const error of [{code:'ECONNREFUSED'},{cause:{code:'ECONNRESET'}},{cause:{cause:{code:'ETIMEDOUT'}}}])
  assert.equal(recoverableRouteError(error),true);
 assert.equal(recoverableRouteError({message:'模型服务 HTTP 401'}),false);
 assert.equal(recoverableRouteError({name:'AbortError',message:'cancelled'}),false);
 for(const code of ['HTML_OUTPUT_TOO_LARGE','HTML_OUTPUT_TRUNCATED'])assert.equal(recoverableRouteError({code}),false);
 const hybrid=new InferenceRouter(routing),strict=new InferenceRouter({...routing,mode:'edge'});
 const error={code:'ECONNREFUSED'};
 assert.equal(hybrid.canUpgrade({location:'edge'},error),true);
 assert.equal(hybrid.canUpgrade({location:'cloud'},error),false);
 assert.equal(hybrid.canUpgrade({location:'edge'},error,{aborted:true}),false);
 assert.equal(strict.canUpgrade({location:'edge'},error),false);
});
