import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm,readFile} from 'node:fs/promises';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {AgentRun} from '../src/engine.mjs';
import {htmlRequest} from '../src/rwkv-html.mjs';
const html='<!DOCTYPE html><html><head><title>报告</title></head><body><table><tr><td>收入</td><td>120000</td></tr></table></body></html>';
async function setup(t){const root=await mkdtemp(join(tmpdir(),'buddy-html-pipeline-'));t.after(()=>rm(root,{recursive:true,force:true}));return root;}
const command={mode:'rwkv',sourceMode:'text',question:'整理数据并生成网页',config:{model:'inkling-2-mini',protocol:'chat'},htmlConfig:{model:'rwkv-g1n-7b-4119',baseUrl:'http://127.0.0.1:7861/v1',apiKey:'secret-do-not-store'}};
test('Inkling answers first, then the model page is saved without replacing the analysis',async t=>{
 const root=await setup(t),calls=[],events=[];
 const run=new AgentRun(command,root,e=>events.push(e),{
  provider:{generate:async(_i,p)=>{if(p.webpageText){calls.push('verify');return {valid:true,issues:[]};}calls.push('inkling');return {answer:'收入120000，待核实成本。'};}},
  htmlGenerator:{generate:async(q,a,_signal,onDelta)=>{calls.push('html');assert.equal(a,'收入120000，待核实成本。');assert.equal(await readFile(join(run.directory,'analysis.md'),'utf8'),a);onDelta(4,'',{phase:'streaming',previewHtml:html,timing:{firstOutputMs:5,firstContentMs:8,firstContentCharacters:4}});return {html};}},
 });const state=await run.execute();assert.equal(state.status,'completed',state.error);assert.equal(state.answer,'收入120000，待核实成本。');assert.deepEqual(calls,['inkling','html']);assert.equal(state.deliverables.length,1);
 assert.equal(state.team,null);assert.equal(state.htmlGeneration.status,'completed');assert.equal(state.deliverables[0].format,'html');assert.ok(events.some(e=>e.type==='html.updated'));
 assert.ok(state.htmlGeneration.pages.every(p=>p.timing.firstContentMs===8&&p.timing.firstContentCharacters===4));
 assert.equal(await readFile(state.deliverables[0].path,'utf8'),html);assert.equal(state.htmlGeneration.review.method,'html-structure');assert.equal(state.htmlGeneration.review.contentChecked,false);assert.ok(!(await readFile(join(run.directory,'run.json'),'utf8')).includes('secret-do-not-store'));
});

test('the final analyst retains chart-ready periods, units, sources and caveats for the webpage model',async t=>{
 const root=await setup(t);
 const report='## 收入趋势\n\n|期间|区域|收入（元）|来源|\n|---|---|---:|---|\n|2026-10|北区|93421|[E7]|\n|2026-11|北区|81507|[E8]|\n\n收入下滑，原因待核实；未提供成本。';
 const run=new AgentRun(command,root,()=>{}, {
  provider:{generate:async(instruction)=>{
   assert.match(instruction,/后续网页模型只会收到最终answer/);
   assert.match(instruction,/时间序列数据表/);
   assert.match(instruction,/不为画图补造历史数据/);
   return {answer:report,generateWebpage:true};
  }},
  htmlGenerator:{generate:async(question,answer)=>{
   assert.equal(answer,report);
   const prompt=htmlRequest(question,answer,'rwkv').contents[0],marker='中文分析报告网页：\n';
   const source=JSON.parse(prompt.slice(prompt.indexOf(marker)+marker.length,prompt.indexOf('\n\n先输出body')));
   assert.equal(source['分析正文'],report);return {html};
  }},
 });
 const state=await run.execute();assert.equal(state.answer,report);
 assert.equal(await readFile(join(run.directory,'analysis.md'),'utf8'),report);
 assert.equal(state.htmlGeneration.status,'completed');
});
test('all team analysis roles use Inkling, HTML runs only after final host summary',async t=>{
 const root=await setup(t);let generated=false;
 const run=new AgentRun({...command,team:{name:'分析团队',speakingMode:'parallel',members:[{id:'reader',name:'整理',prompt:'整理事实'},{id:'analyst',name:'分析',prompt:'分析事实'}]}},root,()=>{},{
 provider:{generate:async(_i,p)=>p.webpageText?{valid:true,issues:[]}:({answer:p.member.id==='host'?'主持人最终答案':'成员答案'})},
 htmlGenerator:{generate:async(_q,a)=>{assert.equal(a,'主持人最终答案');assert.ok(run.state.messages.every(m=>m.status==='completed'));generated=true;return {html};}},
 });const state=await run.execute();assert.equal(state.status,'completed',state.error);assert.ok(generated);assert.ok(state.messages.every(m=>m.model==='inkling-2-mini'));
});
test('webpage failure preserves answer, completed analysis and existing file delivery; retry only regenerates HTML',async t=>{
 const root=await setup(t);let mainCalls=0;
 const run=new AgentRun(command,root,()=>{},{provider:{generate:async(_i,p)=>{if(p.webpageText)return {valid:true,issues:[]};mainCalls++;return {answer:'完整分析答案',files:[{name:'报告.md',content:'正式分析文档'}]};}},htmlGenerator:{generate:async()=>{throw Error('RWKV offline');}}});
 let state=await run.execute();assert.equal(state.status,'completed',state.error);assert.equal(state.htmlGeneration.status,'failed');assert.equal(state.answer,'完整分析答案');assert.equal(state.deliverables[0].format,'md');
 const resumed=AgentRun.resumeHtml(state,run.directory,()=>{},command.htmlConfig,{htmlPageCount:5,htmlGenerator:{generate:async()=>({html})},provider:{generate:async()=>({valid:true,issues:[]})}});
 state=await resumed.retryHtml();assert.equal(mainCalls,1);assert.equal(state.status,'completed');assert.equal(state.htmlGeneration.status,'completed');assert.equal(state.htmlGeneration.pages.length,5);assert.equal(state.deliverables.length,6);assert.equal(await readFile(state.deliverables[0].path,'utf8'),'正式分析文档');
});
test('analysis failure never invokes webpage generation',async t=>{
 const root=await setup(t);const run=new AgentRun(command,root,()=>{},{provider:{generate:async()=>{throw Error('main failure');}},htmlGenerator:{generate:async()=>assert.fail('must not render failed analysis')}});
 const state=await run.execute();assert.equal(state.status,'failed');assert.equal(state.deliverables.length,0);
});
test('cancelling only HTML preserves the completed analysis and does not publish a partial file',async t=>{
 const root=await setup(t);const run=new AgentRun(command,root,()=>{}, {provider:{generate:async()=>({answer:'已完成的分析'})},htmlGenerator:{generate:async()=>{run.cancel();throw run.signal.reason;}}});
 const state=await run.execute();assert.equal(state.answer,'已完成的分析');assert.equal(state.status,'cancelled',state.error);assert.equal(state.htmlGeneration.status,'cancelled');assert.equal(state.deliverables.length,0);
});

test('free generation retains model CSS, scripts and markup while preserving the original report separately',async t=>{
 const root=await setup(t),events=[];let calls=0;
 const source='## 整体月度数据\n\n| 月份 | 销售额 |\n|---|---|\n| 2026-11 | 2,780,000 |\n\n华东销售额约0.78M。\n\n说明：估算值不应作为最终财务结论。';
 const raw='<!DOCTYPE html><html><head><style>.dashboard{display:grid;gap:30px}</style></head><body><main class="dashboard"><h1>整体月度数据</h1><p>销售额2,780,000</p><button id="chart">切换图表</button></main><script>document.getElementById("chart").onclick=()=>{};</script></body></html>';
 const run=new AgentRun({...command,htmlBindData:false},root,e=>events.push(e),{provider:{generate:async()=>{calls++;return {answer:source};}},htmlGenerator:{generate:async(_q,_a,_s,onDelta)=>{onDelta(raw.length,'',{previewHtml:raw});return {html:raw};}}});
 const state=await run.execute();assert.equal(state.htmlGeneration.status,'completed',state.htmlGeneration.error);assert.equal(calls,1);
 const pages=events.filter(e=>e.type==='html.preview').map(e=>e.payload.html);pages.push(await readFile(state.deliverables[0].path,'utf8'));
 for(const page of pages)assert.equal(page,raw);
 assert.equal(state.answer,source);assert.equal(await readFile(join(run.directory,'analysis.md'),'utf8'),source);
 assert.equal(state.htmlGeneration.contentMode,'free-html');assert.equal(state.htmlGeneration.review.contentChecked,false);
});

test('free generation still rejects incomplete HTML instead of publishing a partial page',async t=>{
 const root=await setup(t);const run=new AgentRun(command,root,()=>{},{provider:{generate:async()=>({answer:'原分析保留'})},htmlGenerator:{generate:async()=>({html:'<!DOCTYPE html><html><head></head><body>未完成'})}});
 const state=await run.execute();assert.equal(state.answer,'原分析保留');assert.equal(state.htmlGeneration.status,'failed');assert.equal(state.deliverables.length,0);
});

test('three requests start together and a failed variant preserves the other two',async t=>{
 const root=await setup(t),events=[];let entered=0,release;const barrier=new Promise(resolve=>release=resolve);
 const run=new AgentRun({...command,htmlPageCount:3},root,e=>events.push(e),{provider:{generate:async()=>({answer:'原始分析'})},htmlGenerator:{generate:async(_q,_a,_s,onDelta)=>{
  const index=entered++;const page=html.replace('120000',`page-${index}`);
  onDelta(page.length,'',{previewHtml:page});if(entered===3)release();await barrier;
  if(index===1)throw Error('variant-specific failure');return {html:page};
 }}});
 const state=await run.execute();assert.equal(entered,3);assert.equal(state.answer,'原始分析');assert.equal(state.status,'completed');assert.equal(state.htmlGeneration.status,'partial');assert.equal(state.htmlGeneration.completedCount,2);
 assert.deepEqual(state.htmlGeneration.pages.map(p=>p.status),['completed','failed','completed']);assert.equal(state.deliverables.length,2);
 for(const index of [0,2]){const page=state.htmlGeneration.pages[index];const file=state.deliverables.find(f=>f.id===page.fileId);assert.ok((await readFile(file.path,'utf8')).includes(`page-${index}`));assert.ok(events.some(e=>e.type==='html.preview'&&e.payload.pageIndex===index&&e.payload.verified));}
});

test('ordinary follow-up does not inherit a prior webpage request or spend any RWKV calls',async t=>{
 const root=await setup(t);const run=new AgentRun({...command,question:'这些数字是什么意思',context:{question:'生成网页',answer:'旧回答'}},root,()=>{},
 {provider:{generate:async()=>({answer:'数字的解释',generateWebpage:false})},htmlGenerator:{generate:async()=>assert.fail('ordinary question must not start HTML')}});
 const state=await run.execute();assert.equal(state.htmlGeneration.status,'not_needed');assert.equal(state.answer,'数字的解释');assert.equal(state.deliverables.length,0);
});
test('primary model can recommend pages for a suitable report, but user opt-out takes priority',async t=>{
 for(const [question,expected] of [['根据这些资料整理经营趋势和风险建议',1],['根据这些资料整理经营趋势，不要生成网页',0]]){
  const root=await setup(t);let calls=0;
  const run=new AgentRun({...command,question},root,()=>{},{provider:{generate:async()=>({answer:'综合分析',generateWebpage:true,webpageReason:'适合综合展示'})},htmlGenerator:{generate:async()=>{calls++;return {html};}}});
  const state=await run.execute();assert.equal(calls,expected);assert.equal(state.answer,'综合分析');
 }
});

test('configured one to five pages start together and save independent deliverables',{timeout:10000},async t=>{
 for(const count of [1,2,3,4,5]) {
  const root=await setup(t);let entered=0,release;const barrier=new Promise(resolve=>release=resolve);
  const run=new AgentRun({...command,htmlPageCount:count},root,()=>{}, {
   provider:{generate:async()=>({answer:'同一份正式分析'})},
   htmlGenerator:{generate:async(_q,answer)=>{
    assert.equal(answer,'同一份正式分析');const index=entered++;
    if(entered===count)release();await barrier;
    return {html:html.replace('120000',`variant-${index}`)};
   }},
  });
  const state=await run.execute();
  assert.equal(entered,count);assert.equal(state.htmlGeneration.pageCount,count);
  assert.equal(state.htmlGeneration.status,'completed');assert.equal(state.htmlGeneration.completedCount,count);
  assert.equal(state.deliverables.length,count);assert.equal(new Set(state.deliverables.map(f=>f.name)).size,count);
  for(const page of state.htmlGeneration.pages) {
   const file=state.deliverables.find(f=>f.id===page.fileId);
   assert.ok((await readFile(file.path,'utf8')).includes(`variant-${page.pageIndex}`));
  }
 }
});

test('cloud retries a malformed webpage once with separate billed traces and never reanalyzes or changes the source answer',async t=>{
 const root=await setup(t),events=[];let analysisCalls=0,htmlCalls=0;
 const cloudCommand={...command,htmlConfig:{...command.htmlConfig,htmlTransport:'openai-chat'}};
 const run=new AgentRun(cloudCommand,root,e=>events.push(e),{
  provider:{generate:async()=>{analysisCalls++;return {answer:'正式原分析，收入120000，成本待核实'};}},
  htmlGenerator:{generate:async(_q,answer,_s,onDelta,feedback)=>{
   assert.equal(answer,'正式原分析，收入120000，成本待核实');htmlCalls++;
   onDelta(30,'本次公开输出',{generation:{promptTokens:50,completionTokens:htmlCalls*100,source:'usage'}});
   if(htmlCalls===1)throw Object.assign(new Error('未闭合 HTML'),{code:'HTML_INCOMPLETE',diagnostics:{htmlClosed:false}});
   assert.equal(feedback,'未闭合 HTML');return {html};
  }},
 });
 const state=await run.execute();assert.equal(analysisCalls,1);assert.equal(htmlCalls,2);
 assert.equal(state.htmlGeneration.status,'completed');assert.equal(state.htmlGeneration.pages[0].attempt,2);
 assert.equal(state.deliverables.length,1);assert.equal(state.answer,'正式原分析，收入120000，成本待核实');
 const traces=state.traces.filter(t=>t.kind==='html');
 assert.deepEqual(traces.map(t=>t.status),['failed','completed']);
 assert.equal(traces.reduce((sum,t)=>sum+t.generation.completionTokens,0),300);
 assert.equal(traces[0].diagnostics.htmlClosed,false);assert.equal(traces[0].output,'本次公开输出');
 assert.ok(events.some(e=>e.type==='html.preview'&&e.payload.html===''));
});

test('cloud automatic recovery is bounded and never retries authentication errors or cancellation',async t=>{
 for(const code of ['HTML_INCOMPLETE','HTML_OUTPUT_TOO_LARGE','HTML_OUTPUT_TRUNCATED','HTTP_401','CANCELLED']){
  const root=await setup(t);let calls=0;
  const run=new AgentRun({...command,htmlConfig:{...command.htmlConfig,htmlTransport:'openai-chat'}},root,()=>{}, {
   provider:{generate:async()=>({answer:'已完成的原分析'})},
   htmlGenerator:{generate:async()=>{calls++;if(code==='CANCELLED')run.cancel();throw Object.assign(new Error('测试失败'),{code});}},
  });
  const state=await run.execute();assert.equal(calls,code==='HTML_INCOMPLETE'?2:1);
  assert.equal(state.answer,'已完成的原分析');assert.equal(state.deliverables.length,0);
  assert.equal(state.htmlGeneration.status,code==='CANCELLED'?'cancelled':'failed');
 }
});

test('per-page limits reach every parallel generation and a short preface retry without changing the analysis',async t=>{
 const root=await setup(t),calls=new Map(),answer='已完成分析，收入120000，成本未提供。';let analysisCalls=0;
 const run=new AgentRun({...command,htmlPageCount:3,htmlMaxCharacters:8000},root,()=>{}, {
  provider:{generate:async()=>{analysisCalls++;return {answer};}},
  htmlGenerator:{generate:async(_q,received,_signal,_onDelta,feedback,options)=>{
   assert.equal(received,answer);assert.equal(options.maxCharacters,8000);
   const index=feedback?0:calls.size;calls.set(index,(calls.get(index)||0)+1);
   if(index===0&&!feedback)throw Object.assign(new Error('正文前代码过长'),{code:'HTML_PREFACE_TOO_LONG'});
   return {html};
  }},
 });
 const state=await run.execute();assert.equal(analysisCalls,1);assert.equal(state.answer,answer);
 assert.equal(state.htmlGeneration.status,'completed',state.htmlGeneration.error);
 assert.equal(state.deliverables.length,3);assert.equal(state.htmlGeneration.maxCharacters,8000);
 assert.deepEqual(state.htmlGeneration.pages.map(page=>page.attempt),[2,1,1]);
 assert.equal(state.traces.filter(trace=>trace.kind==='html'&&trace.status==='failed').length,1);
});

test('native size failures stop immediately and a manual retry can choose a larger ceiling',async t=>{
 const root=await setup(t);let calls=0;
 const large=html.replace('</body>','x'.repeat(8100)+'</body>');
 const run=new AgentRun({...command,htmlMaxCharacters:8000},root,()=>{}, {
  provider:{generate:async()=>({answer:'原分析保留'})},
  htmlGenerator:{generate:async()=>{calls++;return {html:large};}},
 });
 const state=await run.execute();assert.equal(calls,1);assert.equal(state.htmlGeneration.status,'failed');
 assert.equal(state.htmlGeneration.pages[0].limitReached,true);
 assert.equal(state.htmlGeneration.pages[0].maxAttempts,1);
 assert.equal(state.answer,'原分析保留');assert.equal(state.deliverables.length,0);
 const retried=AgentRun.resumeHtml(state,run.directory,()=>{},command.htmlConfig,{htmlMaxCharacters:16000,
  htmlGenerator:{generate:async(_q,_a,_s,_d,_f,options)=>{assert.equal(options.maxCharacters,16000);return {html:large};}}});
 const result=await retried.retryHtml();assert.equal(result.htmlGeneration.status,'completed');assert.equal(result.htmlGeneration.maxCharacters,16000);
 assert.equal(result.deliverables.length,1);assert.equal(result.answer,'原分析保留');
});
test('a prompt document keeps the actual answer in preview and file despite a model inventing figures',async t=>{
 const root=await setup(t),events=[];
 const question='这个是什么的内容，最后给生成一个网页';
 const prose='## 文件内容概要\n\n该文件是一份高管经营决策场景的 AI 提示词模板。\n\n### 核心内容\n\n|模块|说明|\n|---|---|\n|用户提示词|本月经营情况怎么样|\n\n### 任务\n\n1. 经营汇总\n2. 看板配置';
 const embedded='\n\n---\n\n以下为您生成的网页：\n\n```html\n<!DOCTYPE html><html><body>错误示例</body></html>\n```';
 let manifest;
 const run=new AgentRun({...command,question},root,e=>events.push(e),{
  provider:{generate:async()=>({answer:prose+embedded})},
  htmlGenerator:{generate:async(q,answer,_signal,_onDelta,_feedback,options)=>{
   manifest=options.reportDesign;
   assert.equal(answer,prose);
   return {html:'<!DOCTYPE html><html><head></head><body><main><p>营收12,480万</p>'+manifest.blocks.map(b=>' <section data-report-slot="'+b.id+'"></section>').join('')+'</main></body></html>'};
  }},
 });
 const state=await run.execute();
 assert.equal(state.htmlGeneration.status,'completed',state.error);
 assert.equal(state.htmlGeneration.pageKind,'document');
 assert.equal(state.htmlGeneration.pages[0].layoutSource,'model');
 assert.equal(state.htmlGeneration.pages[0].review.contentChecked,true);
 assert.equal(state.answer,prose);assert.equal(manifest.kind,'document');
 const previews=events.filter(e=>e.type==='html.preview').map(e=>e.payload.html);
 assert.ok(previews.length>=2);
 for(const page of [...previews,await readFile(state.deliverables[0].path,'utf8')]){
  assert.match(page,/高管经营决策场景/);assert.match(page,/<table>/);assert.match(page,/<li>经营汇总/);
  assert.doesNotMatch(page,/12,480|错误示例|<svg|ANALYSIS REPORT/);
 }
});

test('HTML retry interrupted by offline takeover preserves the answer and completed pages',async t=>{
 const root=await setup(t);
 const run=new AgentRun(command,root,()=>{},{
   provider:{generate:async()=>({answer:'原始分析'})},htmlGenerator:{generate:async()=>({html})}
 });
 const state=await run.execute();
 const retry=AgentRun.resumeHtml(state,run.directory,()=>{},command.htmlConfig,{
   htmlGenerator:{generate:async()=>{retry.goOffline();throw Error('offline');}}
 });
 await retry.retryHtml();
 assert.equal(state.status,'pending');
 assert.equal(state.takeoverPending,true);
 assert.equal(state.answer,'原始分析');
 let generations=0;
 const local=new AgentRun({...command,takeover:true,pageSourceAnswer:state.answer,htmlPageCount:2,
   resumePages:[{html,from:state.id,model:'previous'},null]},root,()=>{},{
   provider:{generate:async()=>assert.fail('unexpected repeated analysis')},
   htmlGenerator:{generate:async()=>{generations++;return {html};}}
 });
 const result=await local.execute();
 assert.equal(result.htmlGeneration.completedCount,2,result.error);
 assert.equal(result.htmlGeneration.pages[0].reusedFrom,state.id);
 assert.equal(generations,1);
});
