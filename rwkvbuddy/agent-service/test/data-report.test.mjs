import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {prepareDataReport,renderDataReport,renderDataChart,verifyDataReport,validDataReportDesign} from '../src/data-report.mjs';
import {htmlReviewDocument} from '../src/html-review.mjs';
import {AgentRun} from '../src/engine.mjs';
test('the largest individual transfers remain visible without becoming a second monthly trend',()=>{
 const report=prepareDataReport('### 本机逐行统计\n\n|月份|正金额合计|\n|---|---|\n|2025-01|102.00|\n|2025-02|200.00|\n\n**大额记录复核**\n\n|原表行号|月份|原始金额|\n|---|---|---|\n|38|2025-02|141.12|\n|29|2025-01|92.10|');
 assert.deepEqual(report.charts.map(c=>c.tableId),['t0']);
 const html=renderDataReport(report);
 assert.match(html,/141\.12/);
 assert.ok(verifyDataReport(html,report).valid);
});
test('step numbers and identifiers in a reference table are not business metrics',()=>{
 const report=prepareDataReport('|步骤|内容|\n|---|---|\n|1|上传资料|\n|2|检查结果|',{sourceName:'01_操作手册.docx'});
 assert.equal(report.kind,'document');assert.equal(report.dataBearing,false);
 const html=renderDataReport(report);
 assert.match(html,/<title>操作手册<\/title>/);assert.match(html,/上传资料/);assert.doesNotMatch(html,/<svg|分析结果可视化/);
});
const source=`## 经营分析

结论：收入下降，原因待核实。

### 公司月度

|月份|未税营收(元)|毛利(元)|毛利率|未回款含税(元)|
|---|---:|---:|---:|---:|
|2026-08|3,620,000|1,049,800|29.0%|0|
|2026-09|3,600,000|1,044,000|29.0%|0|
|2026-10|3,240,000|939,600|29.0%|299,311|
|2026-11|2,780,000|808,000|29.1%|1,798,465|

**关键发现：**
- 未回款仅为金额线索，尚不能判定逾期。

### 华东月度

|月份|华东营收(元)|环比|
|---|---:|---:|
|2026-08|1,850,000|—|
|2026-09|1,760,000|-4.9%|
|2026-10|1,320,000|-25.0%|
|2026-11|780,000|-40.9%|

### 11月区域

|区域|未税营收(元)|
|---|---:|
|华南|1,100,000|
|华北|900,000|
|华东|780,000|

### 建议与局限

补齐流水，仅覆盖原分析，未核对全部明细。
`;
const layout=manifest=>'<!DOCTYPE html><html><head><meta name="report-palette" content="indigo"></head><body><main data-report-columns="2">'+manifest.blocks.map(b=>`<section data-report-slot="${b.id}" data-surface="card"></section>`).join('')+'</main></body></html>';
async function scratch(t){const root=await mkdtemp(join(tmpdir(),'buddy-data-report-'));t.after(()=>rm(root,{recursive:true,force:true}));return root;}

test('dashboard indicators retain the latest period, exact values, units and source scope',()=>{
 const report=prepareDataReport(source);
 assert.equal(report.dataBearing,true);assert.equal(report.tables.length,3);assert.equal(report.charts.length,3);
 assert.deepEqual(report.indicators.map(k=>k.raw),['2,780,000','808,000','29.1%','1,798,465']);
 assert.ok(report.indicators.every(k=>k.period==='2026-11'&&k.scope==='公司月度'));
 const html=renderDataReport(report);
 assert.ok(!html.includes('362,880'));assert.ok(!html.includes('179.8元'));
 const page=htmlReviewDocument(html),text=new Map(page.text.map(n=>[n.id,n.text]));
 assert.deepEqual(page.tables.map(t=>t.rows.map(row=>row.map(cell=>cell.textIds.map(id=>text.get(id)).join('')))),report.tables.map(t=>[t.headers,...t.rows]));
 for(const sentence of ['未回款仅为金额线索，尚不能判定逾期','补齐流水，仅覆盖原分析，未核对全部明细'])assert.ok(html.includes(sentence));
 assert.equal(report.blocks.length,5,'findings must stay with their section instead of becoming an orphan card');
});

test('line and bar geometry is calculated from original values rather than generated flat lines',()=>{
 const report=prepareDataReport(source),line=report.charts[0],bar=report.charts[2];
 assert.deepEqual(line.points.map(p=>p.value),[3620000,3600000,3240000,2780000]);
 const ys=[...renderDataChart(line).matchAll(/<circle[^>]+cy="([\d.]+)"/g)].map(m=>Number(m[1]));
 assert.equal(ys.length,4);assert.ok(ys.every((y,i)=>i===0||y>ys[i-1]));
 assert.deepEqual(bar.points.map(p=>p.value),[1100000,900000,780000]);
 const heights=[...renderDataChart(bar).matchAll(/<rect[^>]+height="([\d.]+)"/g)].map(m=>Number(m[1]));
 assert.ok(heights[0]>heights[1]&&heights[1]>heights[2]);
});

test('bold section titles with dates preserve a dashboard instead of one long undivided text card',()=>{
 const report=prepareDataReport('**结论：金额有待核实。**\n\n**2026-11 分区域聚合**\n\n|区域|收入(元)|\n|---|---:|\n|华东|780000|\n|华南|1100000|\n\n**关键发现：**\n\n不同区域不可当作月份。\n\n**建议**\n\n核对资料。');
 assert.equal(report.blocks.length,3);assert.equal(report.tables[0].title,'2026-11 分区域聚合');
 assert.match(report.blocks[1].html,/关键发现/);assert.match(report.blocks[1].html,/不同区域不可当作月份/);
 assert.equal(report.charts[0].kind,'bar');assert.ok(renderDataReport(report).indexOf('data-chart=')<renderDataReport(report).indexOf('<table>'));
});

test('missing and approximate values are not converted to zero or interpolated, while real zero is preserved',()=>{
 const report=prepareDataReport('## 月度\n\n|月份|收入(元)|\n|---|---:|\n|2026-08|100|\n|2026-09|—|\n|2026-10|50|\n|2026-11|0|');
 const html=renderDataChart(report.charts[0]);
 assert.equal((html.match(/<circle/g)||[]).length,3);assert.equal((html.match(/<polyline/g)||[]).length,1);
 assert.equal((html.match(/data-value="0"/g)||[]).length,1);assert.match(html,/不补零/);
 const gap=prepareDataReport('## 月度\n\n|月份|收入(元)|\n|---|---:|\n|2026-08|100|\n|2026-10|50|');
 assert.ok(!renderDataChart(gap.charts[0]).includes('<polyline'));
 const uncertain=prepareDataReport('## 估算\n\n|月份|收入(元)|\n|---|---:|\n|2026-08|约0.8–0.9M|\n|2026-11|未提供|');
 assert.equal(uncertain.charts.length,0);assert.match(renderDataReport(uncertain),/约0.8–0.9M/);
});

test('mixed scopes, invalid dates, duplicated periods and conflicting units never become an invented chart',()=>{
 const cases=[
  '|月份|区域|收入(元)|\n|---|---|---:|\n|2026-08|华东|100|\n|2026-09|华南|200|',
  '|月份|收入(元)|\n|---|---:|\n|2026-13|100|\n|2026-14|200|',
  '|月份|收入(元)|\n|---|---:|\n|2026-08|100|\n|2026年8月|200|',
  '|月份|收入(元)|\n|---|---:|\n|2026-08|1万元|\n|2026-09|2万元|',
 ];
 for(const table of cases){const report=prepareDataReport('## 数据\n\n'+table);assert.equal(report.charts.length,0);assert.ok(renderDataReport(report).includes('<table>'));}
 assert.deepEqual(prepareDataReport('## 数据\n\n'+cases[0]).indicators,[]);
 assert.deepEqual(prepareDataReport('## 数据\n\n'+cases[2]).indicators,[]);
});

test('model text, numbers, SVG, CSS and scripts cannot replace original report content',()=>{
 const report=prepareDataReport(source),design=layout({blocks:report.shape.blocks}).replace('</main>','<p>营收99999999</p><svg><text>179.8元</text></svg><style>.panel{display:none}</style><script>fetch("https://bad.test")</script></main>');
 assert.equal(validDataReportDesign(report,design),true);
 const html=renderDataReport(report,design);
 for(const forbidden of ['99999999','179.8元','display:none','<script>','bad.test'])assert.ok(!html.includes(forbidden));
 assert.ok(html.includes('#4f46e5'));assert.equal(verifyDataReport(html,report,design).rawDataChecked,false);
 for(const changed of [html.replace('>2,780,000<','>780,000<'),html.replace('data-value="3620000"','data-value="362880"'),html.replace('原因待核实','原因已确认')])assert.throws(()=>verifyDataReport(changed,report,design),/绑定校验失败/);
 assert.equal(validDataReportDesign(report,design.replace('data-report-slot="s0"','data-report-slot="invented"')),false);
 const nested='<!DOCTYPE html><html><head></head><body>'+report.blocks.map(b=>`<section data-report-slot="${b.id}">`).join('')+'</body></html>';
 assert.equal(validDataReportDesign(report,nested),false);
});

test('report previews contain exact original data before the layout request starts, and layout output stays a separate budget',async t=>{
 const root=await scratch(t),events=[];let calls=0;
 const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:{baseUrl:'http://localhost:7861/v1',model:'rwkv'},htmlMaxCharacters:8000},root,e=>events.push(e),{
  provider:{generate:async()=>({answer:source})},htmlGenerator:{generate:async(_q,_a,_s,onDelta,_feedback,options)=>{
   calls++;const initial=events.find(e=>e.type==='html.preview');assert.ok(initial.payload.html.includes('1,798,465'));
   assert.ok(initial.payload.html.includes('<circle'));assert.equal(options.reportDesign.blocks.length,5);
   const html=layout(options.reportDesign);onDelta(html.length,html,{previewHtml:html,generation:{completionTokens:200}});return {html};
  }},
 });
 const state=await run.execute();assert.equal(calls,1);assert.equal(state.htmlGeneration.status,'completed',state.htmlGeneration.error);
 assert.equal(state.htmlGeneration.contentMode,'source-bound');assert.equal(state.answer,source);
 assert.equal(state.htmlGeneration.review.method,'analysis-source-binding');assert.equal(state.htmlGeneration.review.rawDataChecked,false);
 const html=await readFile(state.deliverables[0].path,'utf8');assert.ok(html.length>8000);
 assert.ok(state.htmlGeneration.characters<2400);assert.equal(state.htmlGeneration.documentCharacters,html.length);
 assert.equal(await readFile(join(run.directory,'analysis.md'),'utf8'),source);
});

test('invalid or failed layout cannot corrupt or prevent the usable original-data report',async t=>{
 for(const failure of ['invented','network']){
  const root=await scratch(t);let calls=0;
  const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:{baseUrl:'http://localhost:7861/v1',model:'rwkv'}},root,()=>{}, {
   provider:{generate:async()=>({answer:source})},htmlGenerator:{generate:async()=>{calls++;if(failure==='network')throw Error('connect ECONNREFUSED');return {html:'<!DOCTYPE html><html><head></head><body>营收99999999</body></html>'};}},
  });
  const state=await run.execute();assert.equal(calls,1);assert.equal(state.htmlGeneration.status,'completed');
  assert.equal(state.htmlGeneration.pages[0].designFallback,true);assert.equal(state.htmlGeneration.pages[0].layoutSource,'default');
  const html=await readFile(state.deliverables[0].path,'utf8');assert.ok(!html.includes('99999999'));assert.match(html,/1,798,465/);
  assert.equal(state.traces.find(t=>t.kind==='html').status,'failed');
 }
});

test('cancelling report layout still honors cancellation and leaves the analysis intact',async t=>{
 const root=await scratch(t);let run;
 run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:{baseUrl:'http://localhost:7861/v1',model:'rwkv'}},root,()=>{}, {
  provider:{generate:async()=>({answer:source})},htmlGenerator:{generate:async()=>{run.cancel();throw Error('cancelled');}},
 });
 const state=await run.execute();assert.equal(state.htmlGeneration.status,'cancelled');assert.equal(state.answer,source);assert.equal(state.deliverables.length,0);
});

test('three bound reports start layouts together and a failed layout does not discard any complete report',async t=>{
 const root=await scratch(t);let calls=0,active=0,peak=0;
 const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:{model:'rwkv'},htmlPageCount:3},root,()=>{}, {
  provider:{generate:async()=>({answer:source})},htmlGenerator:{generate:async(_q,_a,_s,_onDelta,_feedback,options)=>{
   const call=++calls;active++;peak=Math.max(peak,active);
   await new Promise(resolve=>setTimeout(resolve,10));active--;
   if(call===2)throw Object.assign(Error('layout token limit'),{code:'HTML_OUTPUT_TRUNCATED'});
   return {html:layout(options.reportDesign)};
  }},
 });
 const state=await run.execute();assert.equal(peak,3);assert.equal(calls,3);
 assert.equal(state.htmlGeneration.status,'completed');assert.equal(state.deliverables.length,3);
 assert.equal(state.htmlGeneration.pages.filter(p=>p.designFallback).length,1);
 for(const file of state.deliverables)assert.match(await readFile(file.path,'utf8'),/1,798,465/);
});

const nativeConfig={baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv-g1n-7b-4119',htmlTransport:'completions'};
test('report streams two separate editorial paragraphs without changing source data',async t=>{
 const {RwkvHtml}=await import('../src/rwkv-html.mjs');
 const first='销售节奏出现波动，应结合订单交付时间判断变化。';
 const second='建议先逐项核对原始订单和开票时间，再检查回款记录。';
 for(const htmlTransport of ['completions','openai-chat']){
   const previews=[],cfg={...nativeConfig,htmlTransport};
   const generator=new RwkvHtml(cfg,{request:async(_, {body,onLine,signal})=>{
     const stream=text=>onLine('data: '+JSON.stringify({choices:[{delta:{content:text}}]}));
     assert.equal(body.max_tokens,320);
     stream((body.prompt?'':'<main data-palette="')+'emerald" data-report-columns="2" data-spacing="compact">');
     assert.ok(!signal.aborted);
     stream('<p>'+first);
     assert.ok(!previews.at(-1).includes(first));
     stream('</p><p>建议');
     assert.ok(previews.at(-1).includes(first));
     assert.ok(!previews.at(-1).includes(second));
     stream(second.slice(2)+'</p>');
     assert.ok(signal.aborted);
     stream('<script>不要显示此内容</script>');
     return {status:200};
   }});
   const state=await new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:cfg},
     await scratch(t),event=>{if(event.type==='html.preview')previews.push(event.payload.html);},
     {provider:{generate:async()=>({answer:source})},htmlGenerator:generator}).execute();
   const page=state.htmlGeneration.pages[0];
   assert.equal(page.layoutSource,'model',page.designError);
   assert.equal(page.review.briefParagraphs,2);
   assert.equal(page.review.briefFactChecked,false);
   assert.equal(source,state.answer);
   assert.ok(previews[0].includes('1,798,465')&&!previews[0].includes(first));
   const html=await readFile(state.deliverables.at(-1).path,'utf8');
   assert.equal(previews.at(-1),html);
   for(const phrase of [first,second,'AI 网页解读','1,798,465'])assert.ok(html.includes(phrase));
   assert.ok(!html.includes('不要显示此内容'));
 }
});
test('length cutoff keeps a verified layout and only complete qualitative text',async()=>{
 const {RwkvHtml}=await import('../src/rwkv-html.mjs');
 const paragraph='复核库存时应结合出入库记录逐项核对。';
 for(const tail of ['<p>这次没有写完','<p>本次金额超过了999999元，违规。</p>','<p><img src=x onerror=alert()>不可信内容。</p>','<p>'+paragraph+'</p>']){
   const generator=new RwkvHtml(nativeConfig,{request:async()=>({status:200,text:JSON.stringify({choices:[{
     text:'blue" data-report-columns="2" data-spacing="comfortable"><p>'+paragraph+'</p>'+tail,finish_reason:'length'
   }]})})});
   const report=prepareDataReport('## 操作流程\n逐项核对货物和库存。',{question:'介绍文档内容',sourceName:'库存.docx'});
   const result=await generator.generate('生成网页','逐项核对货物和库存。',AbortSignal.timeout(1000),()=>{},'',{reportDesign:report.shape});
   assert.deepEqual(result.brief,[{index:0,text:paragraph}]);
   const html=renderDataReport(report,result.html,result.brief);
   assert.ok(html.includes(paragraph));
   assert.ok(verifyDataReport(html,report,result.html,result.brief).valid);
   assert.throws(()=>verifyDataReport(html.replace(paragraph,'替换正文'),report,result.html,result.brief));
 }
});
const serverInfo={isolated_model_worker:true,dynamic_batching:true,vibe_html:{endpoint:'/v1/completions'},models:[nativeConfig.model,'rwkv-g1n-1b-6859']};
const broken={status:500,text:JSON.stringify({error:{message:'推理失败，请查看服务日志'}})};
test('three parallel layouts share one local worker recovery, then retry only their original model',async t=>{
 const {RwkvHtml}=await import('../src/rwkv-html.mjs');
 const root=await scratch(t),seen=[],events=[];
 let calls=0,analyses=0;
 const generator=new RwkvHtml(nativeConfig,{request:async(url,{body,onLine})=>{
   if(!body){seen.push('config');assert.equal(new URL(url).pathname,'/api/config');return {status:200,text:JSON.stringify(serverInfo)};}
   if(body.max_tokens===1){
     seen.push(body.model);
     assert.equal(body.prompt,'OK');assert.equal(body.stream,false);
     return body.model===nativeConfig.model?broken:{status:200,text:'{"choices":[{}]}'};
   }
   assert.equal(body.model,nativeConfig.model);
   if(++calls<=3){onLine('data: '+broken.text);return;}
   const html=layout({blocks:prepareDataReport(source).shape.blocks});
   return {status:200,text:JSON.stringify({choices:[{text:html}]})};
 }});
 const run=new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:nativeConfig,htmlPageCount:3},root,e=>events.push(e),{
   provider:{generate:async()=>{analyses++;return {answer:source};}},htmlGenerator:generator,
 });
 const state=await run.execute();
 assert.equal(analyses,1);
 assert.deepEqual(seen,['config',nativeConfig.model,'rwkv-g1n-1b-6859']);
 assert.equal(calls,6);
 assert.equal(state.deliverables.length,3);
 assert.ok(state.htmlGeneration.pages.every(p=>p.attempt===2&&p.layoutSource==='model'&&p.review.valid));
 assert.ok(events.some(e=>e.type==='trace.delta'&&e.payload.phase==='recovering'));
 assert.ok(state.traces.filter(t=>t.kind==='html').every(t=>t.status==='completed'&&t.recovery==='local-retry'));
});

test('persistent inference failure stops after one retry and preserves a verified downloadable report',async t=>{
 const {RwkvHtml}=await import('../src/rwkv-html.mjs');
 let calls=0;
 const generator=new RwkvHtml(nativeConfig,{request:async(url,{body})=>{
   if(!body)return {status:404,text:''};
   calls++;return broken;
 }});
 const state=await new AgentRun({mode:'rwkv',sourceMode:'text',question:'生成网页',config:{model:'main'},htmlConfig:nativeConfig},await scratch(t),()=>{},{
   provider:{generate:async()=>({answer:source})},htmlGenerator:generator,
 }).execute();
 assert.equal(calls,2);
 const page=state.htmlGeneration.pages[0];
 assert.equal(page.layoutTraceId,state.traces.find(t=>t.kind==='html').id);
 assert.equal(page.designFallback,true);assert.equal(page.status,'completed');
 assert.ok(verifyDataReport(await readFile(state.deliverables[0].path,'utf8'),prepareDataReport(source)).valid);
 assert.equal(state.answer,source);
});

test('remote, unauthorized and interrupted layout calls never trigger checkpoint switching',async()=>{
 const {RwkvHtml}=await import('../src/rwkv-html.mjs');
 for(const scenario of ['remote','401','cancel','partial']){
   let calls=0;
   const controller=new AbortController();
   const config=scenario==='remote'?{...nativeConfig,baseUrl:'https://example.org/v1'}:nativeConfig;
   const gen=new RwkvHtml(config,{request:async(url,{onLine})=>{
     calls++;
     if(scenario==='401')return {...broken,status:401};
     if(scenario==='cancel')controller.abort();
     if(scenario==='partial'){
       onLine('data: {"choices":[{"text":"<html>"}]}');
       onLine('data: '+broken.text);
     }
     return broken;
   }});
   await assert.rejects(gen.generate('test','ok',controller.signal));
   assert.equal(calls,1,scenario);
 }
});
