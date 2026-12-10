import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { RwkvHtml, htmlRequest, HTML_SETTINGS, HTML_PREFIX, extractHtml, htmlDraft, resolveHtmlPageCount } from '../src/rwkv-html.mjs';
const html='<!DOCTYPE html><html><head><title>测试</title></head><body><p>收入120000</p></body></html>';

test('page count defaults to one and accepts only integers from one to five',()=>{
 for(const count of [1,2,3,4,5])assert.equal(resolveHtmlPageCount(count),count);
 for(const invalid of [undefined,null,0,-1,6,999,1.5,'5',NaN,Infinity,{},true])assert.equal(resolveHtmlPageCount(invalid),1);
});
test('report prompt preserves the complete analysis, continuation format and sampling',()=>{
 const body=htmlRequest('分析收入','收入120000','rwkv');
 assert.ok(body.contents[0].startsWith('User: Write HTML: 根据下面已经完成的分析结果，制作一个完整、精美的中文分析报告网页：\n{"分析正文":"收入120000"}\n\n先输出body中的可见正文，较长的style和script放在正文之后，以便尽早显示网页。'));
 assert.equal(body.contents.length,1);assert.ok(body.contents[0].startsWith('User: '+HTML_PREFIX+' '));assert.ok(body.contents[0].endsWith('\n\nAssistant: <think></think'));
 assert.equal(body.messages,undefined);assert.equal(body.enable_thinking,undefined);assert.equal(body.enable_think,false);assert.equal(body.temperature,1);assert.equal(body.top_k,500);assert.equal(body.top_p,.5);
 assert.deepEqual(Object.fromEntries(Object.keys(HTML_SETTINGS).map(k=>[k,body[k]])),HTML_SETTINGS);
 assert.equal(body.chunk_size,1);
 assert.ok(body.contents[0].includes('收入120000'));assert.throws(()=>htmlRequest('问题','','rwkv'),/分析尚未完成/);
 const prompt=htmlRequest('请重新聚合所有区域并补充缺失数字','已核算华东营收780000，华南未核算。','rwkv').contents[0];
 assert.ok(!prompt.includes('请重新聚合所有区域并补充缺失数字'));
 assert.ok(!/Unsplash|三个以上|120行|写满具体文案/.test(prompt));
 assert.ok(prompt.includes('780000'));
 assert.ok(!/data-report-slot|data-report-columns|占位|report-palette|不能拆开|顺序不变/.test(prompt));
 const marker='中文分析报告网页：\n';
 const data=JSON.parse(prompt.slice(prompt.indexOf(marker)+marker.length,prompt.indexOf('\n\n先输出body')));
 assert.deepEqual(data,{分析正文:'已核算华东营收780000，华南未核算。'});
 assert.deepEqual(HTML_SETTINGS,{temperature:1,top_k:500,top_p:.5,max_tokens:16000,presence_penalty:1,count_penalty:.1,penalty_decay:.99,chunk_size:1,stream:true,enable_think:false,pad_zero:true});
 assert.ok(!Object.keys(body).some(key=>key.startsWith('alpha_')));
 const retry=htmlRequest('原问题','正式答案','rwkv','区域与客户口径混淆').contents[0];
 assert.ok(!retry.includes('区域与客户口径混淆'));
});

test('dashboard guidance keeps comparable reports consistent without importing reference mock data',()=>{
 const source='## 已核实经营数据\n\n|期间|区域|收入（元）|来源|\n|---|---|---:|---|\n|2026-10|北区|93421|[E7]|\n|2026-11|北区|81507|[E8]|\n\n结论：北区收入下滑；原因待核实。\n局限：未提供成本。';
 const prompt=htmlRequest('生成网页',source,'rwkv').contents[0];
 const marker='中文分析报告网页：\n';
 const data=JSON.parse(prompt.slice(prompt.indexOf(marker)+marker.length,prompt.indexOf('\n\n先输出body')));
 assert.deepEqual(data,{分析正文:source});
 assert.match(prompt,/相似资料保持相同的栏目顺序和视觉风格/);
 assert.match(prompt,/至少两个同口径时间点及对应数值/);
 assert.match(prompt,/缺少同口径多期数据，无法展示趋势/);
 assert.match(prompt,/内联SVG/);assert.match(prompt,/不依赖外网CDN/);
 assert.match(prompt,/正文与图表使用同一组原始数值/);assert.match(prompt,/禁止模拟、演示、随机数据/);
 assert.match(prompt,/缺失点保留空缺，不补0、不插值/);
 assert.match(prompt,/单个客户金额标成区域总额/);
 assert.ok(!/12,580|48,620|52000|49800|X-Pro14/.test(prompt));
});
test('extractor rejects incomplete documents and strips surrounding thought or markdown',()=>{
 assert.equal(extractHtml('<html><body>partial'),null);assert.equal(extractHtml('<!DOCTYPE html><html><body>x</body></html>'),null);
 assert.equal(extractHtml('<think>排版</think>\n```html\n'+html+'\n```'),html);
 const scripted=html.replace('<p>', '<script>const example="</body></html>";</script><p>');
 assert.equal(extractHtml(scripted),scripted);
 assert.equal(extractHtml('<!DOCTYPE html><html><head></head><body><script>const example="</body></html>";'),null);
});
test('preview shows the model-authored partial page while HTML is streaming',async()=>{
 const partial='<!DOCTYPE html><html><head><title>报告</title></head><body><h1>生成中</h1>';
 assert.equal(htmlDraft('<think>private</think>'+partial),partial);
 assert.equal(htmlDraft('<think>'+partial), '');
 assert.equal(htmlDraft('<!DOCTYPE html><html><head>'), '');
 let observed=false;const previews=[];
 const gen=new RwkvHtml({baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv'},{request:async(_u,{onLine})=>{
   const bodyAt=partial.indexOf('<body>');
   onLine('data: '+JSON.stringify({choices:[{index:0,text:partial.slice(0,bodyAt)}]}));
   assert.equal(observed,false);
   onLine('data: '+JSON.stringify({choices:[{index:0,text:partial.slice(bodyAt)}]}));
   assert.ok(observed,'preview must arrive while the HTTP request is still running');
   onLine('data: '+JSON.stringify({choices:[{index:0,text:'</body></html>',finish_reason:'stop'}]}));
   return {status:200};
 }});
 const result=await gen.generate('问题','答案',AbortSignal.timeout(1000),(_n,_text,status)=>{if(status.previewHtml&&status.phase!=='requesting'){observed=true;previews.push(status.previewHtml);}});
 assert.ok(previews.includes(partial));assert.equal(result.html,partial+'</body></html>');for(const preview of previews)assert.ok(!preview.includes('private'));
});

test('full-page output keeps all model CSS and first visible text bypasses the preview throttle',async()=>{
 const updates=[];
 const head='<!DOCTYPE html><html><head><title>完整设计</title><style>'+'.card{padding:24px;}'.repeat(400)+'</style></head>';
 const opening='<body><h1>';
 const title='经营分析';
 const ending='</h1><p>收入120000</p><script>const n=1;</script></body></html>';
 const gen=new RwkvHtml({baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv'},{request:async(_u,{body,onLine})=>{
   assert.ok(body.prompt.endsWith('\n\nAssistant: <think></think'));
   assert.ok(!body.prompt.includes('<!DOCTYPE html>'));
   assert.equal(updates[0].length,0);
   assert.equal(updates[0].status.previewHtml,undefined);
   onLine('data: '+JSON.stringify({choices:[{text:head}]}));
   assert.ok(updates.every(u=>!u.status.previewHtml));
   onLine('data: '+JSON.stringify({choices:[{text:opening}]}));
   onLine('data: '+JSON.stringify({choices:[{text:title}]}));
   const first=updates.find(u=>u.status.previewHtml?.includes('经营分析'));
   assert.ok(first,'first title must bypass the preview debounce');
   assert.equal(first.length,head.length+opening.length+title.length);
   assert.ok(first.status.timing.firstOutputMs>=0);
   assert.ok(first.status.timing.firstContentMs>=first.status.timing.firstOutputMs);
   assert.equal(first.status.timing.firstContentCharacters,first.length);
   assert.ok(first.status.previewHtml.includes(head));
   onLine('data: '+JSON.stringify({choices:[{text:ending}]}));
   return {status:200};
 }});
 const result=await gen.generate('问题','答案',AbortSignal.timeout(1000),(length,_text,status)=>updates.push({length,status}));
 assert.equal(result.html,head+opening+title+ending);
 assert.ok(extractHtml(result.html));
 assert.ok(result.timing.firstContentMs>=0);
});

test('unfinished styles and comments are not counted as visible report content',async()=>{
 const gen=new RwkvHtml({baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv'},{request:async(_u,{onLine})=>{
   onLine('data: '+JSON.stringify({choices:[{text:'<!DOCTYPE html><html><head></head><body><style>body{color:red}'}]}));
   onLine('data: '+JSON.stringify({choices:[{text:'</style><!-- preparing'}]}));
   onLine('data: '+JSON.stringify({choices:[{text:' --><p>正文</p></body></html>'}]}));
   return {status:200};
 }});
 const updates=[];
 await gen.generate('问题','答案',AbortSignal.timeout(1000),(_n,_t,s)=>updates.push(s));
 for(const s of updates.filter(s=>s.previewHtml&&!s.previewHtml.includes('正文')))
   assert.equal(s.timing?.firstContentMs,undefined);
 assert.ok(updates.at(-1).timing.firstContentMs>=0);
});
test('real HTTP stream cancels its own request at complete HTML, leaving unrelated work untouched',async t=>{
 let received,closed=false;
 const server=http.createServer((req,res)=>{let text='';req.on('data',c=>text+=c);req.on('end',()=>{
  received=JSON.parse(text);res.writeHead(200,{'Content-Type':'text/event-stream'});
  res.write('data: '+JSON.stringify({choices:[{index:0,text:html.slice(0,30)}]})+'\n\n');
  res.write('data: '+JSON.stringify({rwkv:{generated_tokens:40},choices:[{index:0,text:html.slice(30)}]})+'\n\n');
  res.on('close',()=>{closed=true;});
 });});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));t.after(()=>server.close());
 const gen=new RwkvHtml({baseUrl:`http://127.0.0.1:${server.address().port}/v1`,model:'rwkv'});
 const result=await gen.generate('分析','收入120000',AbortSignal.timeout(3000));assert.equal(result.html,html);assert.ok(received.prompt.startsWith('User: '));assert.equal(received.contents,undefined);assert.equal(received.presence_penalty,1);assert.equal(received.alpha_presence,undefined);
 await new Promise(r=>setTimeout(r,30));assert.ok(closed);
});
test('incomplete output, backend rejection and cancellation are not published as completed webpages',async()=>{
 const config={baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv'};
 const bad=new RwkvHtml(config,{request:async(_u,{onLine})=>{onLine('data: '+JSON.stringify({choices:[{delta:{content:'<!DOCTYPE html>'},finish_reason:'length'}]}));onLine('data: [DONE]');return {status:200};}});
 await assert.rejects(bad.generate('问题','答案',AbortSignal.timeout(1000)),/16000 token/);
 await assert.rejects(new RwkvHtml(config,{request:async()=>({status:400})}).generate('问题','答案',AbortSignal.timeout(1000)),/HTTP 400/);
 const controller=new AbortController();controller.abort();
 await assert.rejects(new RwkvHtml(config,{request:async()=>{throw controller.signal.reason;}}).generate('问题','答案',controller.signal),/abort/i);
});
