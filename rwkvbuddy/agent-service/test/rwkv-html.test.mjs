import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { RwkvHtml, htmlRequest, HTML_SETTINGS, HTML_PREFIX, HTML_NATIVE_PREFIX,HTML_LAYOUT_PREFIX,HTML_BASE_CSS,extractHtml, htmlDraft, resolveHtmlPageCount, htmlOutputRepeats,resolveHtmlMaxCharacters,htmlLimits,HTML_EARLY_CONTENT_LIMIT } from '../src/rwkv-html.mjs';
const html='<!DOCTYPE html><html><head><title>测试</title></head><body><p>收入120000</p></body></html>';

test('page count defaults to one and accepts only integers from one to five',()=>{
 for(const count of [1,2,3,4,5])assert.equal(resolveHtmlPageCount(count),count);
 for(const invalid of [undefined,null,0,-1,6,999,1.5,'5',NaN,Infinity,{},true])assert.equal(resolveHtmlPageCount(invalid),1);
});
test('report prompt preserves the complete analysis, continuation format and sampling',()=>{
 const body=htmlRequest('分析收入','收入120000','rwkv');
 assert.ok(body.contents[0].startsWith('User: Write HTML: 根据下面已经完成的分析结果，制作一个完整、精美的中文分析报告网页：\n{"分析正文":"收入120000"}\n\n先输出body中的可见正文，较长的style和script放在正文之后，以便尽早显示网页。'));
 assert.equal(body.contents.length,1);assert.ok(body.contents[0].startsWith('User: '+HTML_PREFIX+' '));assert.ok(body.contents[0].endsWith('\n\nAssistant: <think></think>\n'+HTML_NATIVE_PREFIX));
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
 assert.deepEqual(HTML_SETTINGS,{temperature:1,top_k:500,top_p:.5,max_tokens:3200,presence_penalty:1,count_penalty:.1,penalty_decay:.99,chunk_size:1,stream:true,enable_think:false,pad_zero:true});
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

test('full-page output keeps compact model CSS and first visible text bypasses the preview throttle',async()=>{
 const updates=[];
 const head='<!DOCTYPE html><html><head><title>完整设计</title><style>'+'.card{padding:24px;}'.repeat(20)+'</style></head>';
 const opening='<body><h1>';
 const title='经营分析';
 const ending='</h1><p>收入120000</p><script>const n=1;</script></body></html>';
 const gen=new RwkvHtml({baseUrl:'http://127.0.0.1:7861/v1',model:'rwkv'},{request:async(_u,{body,onLine})=>{
   assert.ok(body.prompt.endsWith(HTML_NATIVE_PREFIX));
   assert.ok(body.prompt.includes('<!DOCTYPE html>'));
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
 await assert.rejects(bad.generate('问题','答案',AbortSignal.timeout(1000)),/3200 token/);
 await assert.rejects(new RwkvHtml(config,{request:async()=>({status:400})}).generate('问题','答案',AbortSignal.timeout(1000)),/HTTP 400/);
 const controller=new AbortController();controller.abort();
 await assert.rejects(new RwkvHtml(config,{request:async()=>{throw controller.signal.reason;}}).generate('问题','答案',controller.signal),/abort/i);
});

const cloudConfig={baseUrl:'http://127.0.0.1:9999/v1',model:'cloud',htmlTransport:'openai-chat'};

test('HTML budgets require a complete document and scale tokens with the chosen character ceiling',()=>{
 for(const size of [8000,12000,16000,24000])assert.equal(resolveHtmlMaxCharacters(size),size);
 for(const invalid of [undefined,null,0,999,500000,'24000',NaN,Infinity,{},true])assert.equal(resolveHtmlMaxCharacters(invalid),8000);
 assert.equal(htmlLimits(12000).maxTokens,4800);assert.equal(htmlLimits(24000).maxTokens,9600);
 const source='收入120000，成本未提供，原因待核实。';
 const prompt=htmlRequest('网页',source,'rwkv','',{maxCharacters:8000});
 assert.equal(prompt.max_tokens,3200);
 assert.match(prompt.contents[0],/你正在h1内续写/);
 assert.match(prompt.contents[0],/不要重新输出DOCTYPE、html、head、body/);
 assert.match(prompt.contents[0],/不要新增任何style、link、script标签或行内style属性/);
 assert.ok(!prompt.contents[0].includes('body末尾只写一个精简style'));
 assert.match(prompt.contents[0],/目标不超过6000字符/);
 assert.match(prompt.contents[0],/硬上限8000字符/);
 assert.match(prompt.contents[0],/不删改关键数据、结论、口径冲突、来源或局限/);
 const retry=htmlRequest('网页',source,'rwkv','上次输出太长',{maxCharacters:8000}).contents[0];
 assert.match(retry,/不要在正文后追加CSS/);assert.match(retry,/不续写上次内容/);
 const chat=htmlRequest('网页',source,'cloud','',{nativePrefill:false}).contents[0];
 assert.match(chat,/前500字符内必须出现body、真实报告标题h1和第一条真实结论/);
 assert.match(chat,/head仅放字符集、viewport和title/);
 assert.match(chat,/所有CSS合计不超过800字符/);
});

test('native continuation starts at the actual report title using the provided compact stylesheet',async()=>{
 const continuation='经营分析</h1><p>收入120000，成本未提供。</p></header><section><h2>资料局限</h2><p>仅有收入汇总。</p></section></main></body></html>';
 const updates=[];
 const gen=new RwkvHtml({baseUrl:'http://localhost:7861/v1',model:'rwkv'},{request:async(_url,{body,onLine})=>{
  assert.ok(body.prompt.endsWith(HTML_NATIVE_PREFIX));
  onLine('data: '+JSON.stringify({choices:[{text:'经营分析'}]}));
  assert.ok(updates.at(-1).previewHtml.includes('<h1>经营分析'));
  onLine('data: '+JSON.stringify({choices:[{text:continuation.slice(4)}]}));return {status:200};
 }});
 const result=await gen.generate('网页','收入120000，成本未提供。',AbortSignal.timeout(1000),(_n,_t,status)=>updates.push(status));
 assert.equal(result.html,HTML_NATIVE_PREFIX+continuation);
 assert.ok(result.html.includes(HTML_BASE_CSS));assert.ok(HTML_BASE_CSS.length<800);
 assert.equal(result.timing.firstContentCharacters,HTML_NATIVE_PREFIX.length+4);
});

test('data-report layout uses a short separate budget and can contain empty source slots without fake visible text',async()=>{
 const manifest={blocks:Array.from({length:20},(_,i)=>({id:`s${i}`,title:`报告章节${i}`,kind:'section'}))};
 const slots=manifest.blocks.map(b=>`<section data-report-slot="${b.id}" data-surface="card" data-report-columns="1"></section>`).join('');
 for(const htmlTransport of ['completions','openai-chat']){
  const gen=new RwkvHtml({...cloudConfig,htmlTransport},{request:async(_url,{body,onLine})=>{
   assert.equal(body.max_tokens,320);
   const user=htmlTransport==='openai-chat'?body.messages[1].content:body.prompt;
   assert.match(user,/已完成分析/);
   assert.match(user,/撰写两段/);
   assert.doesNotMatch(user,/报告章节|data-report-slot/);
   if(htmlTransport==='completions'){
    assert.ok(body.prompt.endsWith(HTML_LAYOUT_PREFIX));
    assert.equal(body.presence_penalty,0);assert.equal(body.count_penalty,0);assert.equal(body.temperature,.2);
    for(const text of ['eme','rald" data-report-columns="1"',' data-spacing="compact">','<p>不应带入</p>']){
      onLine('data: '+JSON.stringify({choices:[{text}]}));
    }
    return {status:200};
   }
   // A chat endpoint may still respond with the former full slot document.
   const content='<!DOCTYPE html><html><head></head><body><main>'+slots+'</main></body></html>';
   assert.ok(content.length>1500);
   onLine('data: '+JSON.stringify({choices:[{delta:{content}}]}));return {status:200};
  }});
  const result=await gen.generate('网页','已完成分析',AbortSignal.timeout(1000),()=>{},'',{reportDesign:manifest});
  assert.equal((result.html.match(/data-report-slot=/g)||[]).length,20);
  if(htmlTransport==='completions'){
    assert.match(result.html,/report-palette" content="emerald"/);
    assert.match(result.html,/report-spacing" content="compact"/);
    assert.match(result.html,/data-report-columns="1"/);
    assert.doesNotMatch(result.html,/不应带入/);
  }
 }
});

test('native layout rejects unexpected attributes or a model rewriting the answer',async()=>{
 const reportDesign={blocks:[{id:'s0',kind:'lead'}]};
 for(const text of ['blue" onclick="alert(1)" data-report-columns="1" data-spacing="compact">','<section><p>模型重写的正文</p></section>']){
   const gen=new RwkvHtml({...cloudConfig,htmlTransport:'completions'},{request:async(_url,{onLine})=>{
     onLine('data: '+JSON.stringify({choices:[{text}]}));
   }});
   await assert.rejects(gen.generate('网页','真实内容',AbortSignal.timeout(1000),()=>{},'',{reportDesign}),{code:'HTML_LAYOUT_INVALID'});
 }
});

test('a visible report header streams before the late stylesheet and full styling remains in the saved document',async()=>{
 const opening='<!DOCTYPE html><html><head><meta charset="utf-8"><title>报告</title></head><body><h1>经营报告</h1><p>收入120000，成本未提供。</p>';
 const style='<style>'+'.card{padding:16px;color:#2563eb}'.repeat(50)+'</style>';
 let preview;
 const gen=new RwkvHtml({baseUrl:'http://localhost:7861/v1',model:'rwkv'},{request:async(_url,{onLine})=>{
  onLine('data: '+JSON.stringify({choices:[{text:opening}]}));
  assert.ok(preview?.includes('收入120000'));assert.ok(!preview.includes('<style>'));
  onLine('data: '+JSON.stringify({choices:[{text:style+'</body></html>'}]}));return {status:200};
 }});
 const result=await gen.generate('网页','收入120000，成本未提供。',AbortSignal.timeout(1000),(_n,_text,status)=>{if(status.previewHtml)preview=status.previewHtml;});
 assert.equal(result.html,opening+style+'</body></html>');
 assert.ok(result.timing.firstContentCharacters<500);
});

test('long CSS before any visible body text aborts the HTTP request and preserves a recoverable failure',async()=>{
 let requestSignal;
 const gen=new RwkvHtml({baseUrl:'http://localhost:7861/v1',model:'rwkv'},{request:async(_url,{signal,onLine})=>{
  requestSignal=signal;
  onLine('data: '+JSON.stringify({choices:[{text:'<!DOCTYPE html><html><head><style>'+'.card{padding:16px}'.repeat(100)}]}));
  throw Error('must not keep generating');
 }});
 const signal=AbortSignal.timeout(1000);
 await assert.rejects(gen.generate('网页','原分析',signal),error=>{
  assert.equal(error.code,'HTML_PREFACE_TOO_LONG');assert.ok(error.diagnostics.publicCharacters>HTML_EARLY_CONTENT_LIMIT);return true;
 });
 assert.equal(requestSignal.aborted,true);assert.equal(signal.aborted,false);
});

test('a real HTTP preface failure closes only that request and retains its retryable error code',async t=>{
 let closed=false;
 const server=http.createServer(async(req,res)=>{
  for await(const _chunk of req){}
  res.on('close',()=>{closed=true;});res.writeHead(200,{'Content-Type':'text/event-stream'});
  res.write('data: '+JSON.stringify({choices:[{text:'<!DOCTYPE html><html><head><style>'+'.card{padding:16px}'.repeat(100)}]})+'\n\n');
 });
 await new Promise(done=>server.listen(0,'127.0.0.1',done));
 t.after(()=>{server.closeAllConnections();server.close();});
 const signal=new AbortController().signal;
 const gen=new RwkvHtml({baseUrl:`http://127.0.0.1:${server.address().port}/v1`,model:'rwkv'});
 await assert.rejects(gen.generate('网页','原分析',signal),error=>error.code==='HTML_PREFACE_TOO_LONG');
 await new Promise(done=>setTimeout(done,30));assert.equal(closed,true);assert.equal(signal.aborted,false);
});

test('both transports enforce their selected limit for partial and already complete output without cutting HTML',async()=>{
 for(const transport of ['completions','openai-chat'])for(const closed of [false,true]){
  const content=html.replace('</body>','x'.repeat(8100)+'</body>');
  const source=closed?content:content.replace('</body></html>','');let requestSignal;
  const gen=new RwkvHtml({...cloudConfig,htmlTransport:transport},{request:async(_url,{signal,body,onLine})=>{
   requestSignal=signal;assert.equal(body.max_tokens,3200);
   onLine('data: '+JSON.stringify({choices:[transport==='openai-chat'?{delta:{content:source}}:{text:source}],usage:{completion_tokens:4000}}));return {status:200};
  }});
  await assert.rejects(gen.generate('网页','原分析',AbortSignal.timeout(1000),()=>{},'',{maxCharacters:8000}),error=>{
   assert.equal(error.code,'HTML_OUTPUT_TOO_LARGE');assert.equal(error.diagnostics.maxCharacters,8000);return true;
  });assert.equal(requestSignal.aborted,true);
 }
 const boundary=html.replace('</body>','x'.repeat(8000-html.length)+'</body>');
 const gen=new RwkvHtml(cloudConfig,{request:async()=>({status:200,text:JSON.stringify({choices:[{message:{content:boundary}}]})})});
 assert.equal((await gen.generate('网页','原分析',AbortSignal.timeout(1000))).html.length,8000);
});

test('cloud coding disables reasoning and syntax penalties and accepts a buffered JSON completion',async()=>{
 let body;
 const gen=new RwkvHtml(cloudConfig,{request:async(_url,options)=>{
  body=options.body;
  return {status:200,text:JSON.stringify({choices:[{message:{content:html},finish_reason:'stop'}],usage:{prompt_tokens:100,completion_tokens:200}})};
 }});
 const result=await gen.generate('网页','已核实收入120000',AbortSignal.timeout(1000));
 assert.equal(result.html,html);assert.equal(result.generation.completionTokens,200);
 assert.equal(body.temperature,.2);assert.equal(body.top_p,.9);
 assert.equal(body.presence_penalty,0);assert.equal(body.frequency_penalty,0);
 assert.equal(body.enable_thinking,false);assert.equal(body.chat_template_kwargs.enable_thinking,false);
 assert.equal(body.reasoning_effort,'none');assert.equal(body.top_k,undefined);
 assert.ok(!body.messages[1].content.includes('上次网页未完整交付'));
});

test('cloud retry instructions preserve the original analysis and do not request a continuation',async()=>{
 let prompt;
 const gen=new RwkvHtml(cloudConfig,{request:async(_u,{body,onLine})=>{
  prompt=body.messages[1].content;
  onLine('data: '+JSON.stringify({choices:[{delta:{content:html}}]}));return {status:200};
 }});
 await gen.generate('网页','原始数据120000，成本未知',AbortSignal.timeout(1000),()=>{},'未提交完整 HTML');
 assert.ok(prompt.includes(JSON.stringify({分析正文:'原始数据120000，成本未知'})));
 assert.match(prompt,/上次网页未完整交付/);assert.match(prompt,/不能续写上次/);
});

test('cloud missing doctype is normalized only for an explicitly complete document',async()=>{
 const run=content=>new RwkvHtml(cloudConfig,{request:async(_u,{onLine})=>{
  onLine('data: '+JSON.stringify({choices:[{delta:{content},finish_reason:'stop'}]}));
  onLine('data: [DONE]');return {status:200};
 }}).generate('网页','原分析',AbortSignal.timeout(1000));
 const body=html.replace('<!DOCTYPE html>','');
 assert.equal((await run('```html\n'+body+'\n```')).html,'<!DOCTYPE html>\n'+body);
 await assert.rejects(run(body.replace('</body></html>','')),error=>error.code==='HTML_INCOMPLETE');
 await assert.rejects(run('<script>const fake="'+body+'";</script>'),error=>error.code==='HTML_INCOMPLETE');
});

test('failed cloud replies retain bounded public diagnostics without logging private reasoning',async()=>{
 const updates=[];const partial='<html><head></head><body><h1>未完成';
 const gen=new RwkvHtml(cloudConfig,{request:async(_u,{onLine})=>{
  onLine('data: '+JSON.stringify({choices:[{delta:{reasoning_content:'PRIVATE_REASONING_ONLY'}}]}));
  onLine('data: '+JSON.stringify({choices:[{delta:{content:partial},finish_reason:'stop'}],usage:{prompt_tokens:100,completion_tokens:50}}));
  onLine('data: [DONE]');return {status:200};
 }});
 await assert.rejects(gen.generate('网页','原分析',AbortSignal.timeout(1000),(length,output,status)=>updates.push({length,output,...status})),error=>{
  assert.equal(error.code,'HTML_INCOMPLETE');assert.equal(error.diagnostics.finishReason,'stop');
  assert.equal(error.diagnostics.htmlClosed,false);assert.equal(error.diagnostics.reasoningCharacters,22);return true;
 });
 assert.equal(updates.at(-1).phase,'failed');assert.ok(updates.at(-1).output.includes(partial));
 assert.ok(!JSON.stringify(updates).includes('PRIVATE_REASONING_ONLY'));
});

test('cloud stops placeholder and natural-language loops without rejecting repeated table rows, CSS or SVG',async()=>{
 const filler='<div style="display:none">占位清理结束。</div>\n'.repeat(8);
 assert.equal(htmlOutputRepeats(filler),true);
 assert.equal(htmlOutputRepeats('<!-- CONTINUE BELOW -->\n<!-- REAL CONTENT RESUMES HERE -->\n'.repeat(6)),true);
 assert.equal(htmlOutputRepeats('一本万利'.repeat(60)),true);
 const valid=html.replace('</body>','<table>'+ '<tr><td>未提供</td><td>0</td></tr>'.repeat(100)+'</table><svg>'+ '<circle cx="10" cy="10" r="2"/>'.repeat(100)+'</svg><style>'+'.card{padding:16px}'.repeat(100)+'</style></body>');
 assert.equal(htmlOutputRepeats(valid),false);
 const bad=new RwkvHtml(cloudConfig,{request:async(_u,{onLine})=>{
  onLine('data: '+JSON.stringify({choices:[{delta:{content:'<!DOCTYPE html><html><head></head><body>'+filler}}]}));return {status:200};
 }});
 await assert.rejects(bad.generate('网页','原分析',AbortSignal.timeout(1000)),error=>error.code==='HTML_REPETITION');
 const good=new RwkvHtml(cloudConfig,{request:async(_u,{onLine})=>{
  onLine('data: '+JSON.stringify({choices:[{delta:{content:valid}}]}));return {status:200};
 }});
 assert.equal((await good.generate('网页','原分析',AbortSignal.timeout(1000),()=>{},'',{maxCharacters:12000})).html,valid);
});
test('document and general prompts omit finance-specific instructions on both transports',()=>{
 for(const nativePrefill of [true,false]){
  for(const reportDesign of [undefined,{kind:'document',blocks:[{id:'s0',title:'说明'}]}]){
   const prompt=htmlRequest('文件讲什么','这是提示词模板，说明如何解读销售资料。','rwkv','',{nativePrefill,reportDesign}).contents[0];
   assert.doesNotMatch(prompt,/经营、销售、财务|趋势图|指标卡|分类对比|真实图表/);
   assert.match(prompt,/文档/);
   if(reportDesign && !nativePrefill)assert.match(prompt,/讲清文档用途/);
   if(reportDesign && nativePrefill)assert.ok(prompt.endsWith(HTML_LAYOUT_PREFIX));
  }
  const regular=htmlRequest('生成网页','公园游览路线和开放时间','rwkv','',{nativePrefill}).contents[0];
  assert.doesNotMatch(regular,/经营|指标卡|趋势图|分析报告/);
 }
});
