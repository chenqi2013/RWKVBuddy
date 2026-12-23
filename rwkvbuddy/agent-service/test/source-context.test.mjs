import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,mkdir,writeFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {zipSync,strToU8} from 'fflate';
import {sourceContext,sourceTokenBudget,estimateTokens,readTextPage,compactReadHistory} from '../src/source-context.mjs';
import {readAttachments,parseDocument} from '../src/attachments.mjs';
import {workspaceFacts} from '../src/workspace.mjs';
import {indexProject,prepareDocuments,documentFacts,projectTool,projectCoverage} from '../src/project-workspace.mjs';
import {analysisTool} from '../src/analysis-tools.mjs';
import {AgentRun} from '../src/engine.mjs';

const entry=(content,id='E1')=>[{id,path:id}, {content,lines:content.split('\n').length}];
async function scratch(t){const root=await mkdtemp(join(tmpdir(),'buddy-source-budget-'));t.after(()=>rm(root,{recursive:true,force:true}));return root;}
function tenSheets(){
 const names=Array.from({length:10},(_,i)=>`工作表${i+1}`),files={
  'xl/workbook.xml':`<workbook xmlns:r="r"><sheets>${names.map((name,i)=>`<sheet name="${name}" state="${i===9?'hidden':'visible'}" r:id="rId${i+1}"/>`).join('')}</sheets></workbook>`,
  'xl/_rels/workbook.xml.rels':`<Relationships>${names.map((_,i)=>`<Relationship Id="rId${i+1}" Target="worksheets/sheet${i+1}.xml"/>`).join('')}</Relationships>`};
 names.forEach((name,i)=>files[`xl/worksheets/sheet${i+1}.xml`]=`<worksheet><sheetData><row><c r="A1" t="inlineStr"><is><t>${name} ${'x'.repeat(1800)}</t></is></c></row></sheetData></worksheet>`);
 return zipSync(Object.fromEntries(Object.entries(files).map(([name,text])=>[name,strToU8(text)])));
}

test('text over 12000 and 120000 characters is supplied in full when the configured context allows it',()=>{
 for(const [size,contextWindowTokens] of [[24000,32768],[150000,262144]]){
  const [source]=sourceContext([entry('x'.repeat(size))],{tokenBudget:sourceTokenBudget({contextWindowTokens})});
  assert.equal(source.excerpt.length,size);assert.equal(source.textComplete,true);
 }
 const large=sourceTokenBudget({contextWindowTokens:262144});
 assert.ok(large>sourceTokenBudget({contextWindowTokens:32768}));
 assert.ok(sourceTokenBudget({contextWindowTokens:32768},{history:'x'.repeat(20000)})<sourceTokenBudget());
});

test('over-budget text shares room across files and advertises exact remaining cursors',()=>{
 const entries=[entry('汉字'.repeat(20000)),entry('y'.repeat(60000),'E2'),entry('small','E3')];
 const packed=sourceContext(entries,{tokenBudget:4096});
 assert.ok(packed[0].providedCharacters>0&&packed[1].providedCharacters>0);
 assert.equal(packed[2].excerpt,'small');
 assert.ok(packed.slice(0,2).every(s=>s.textComplete===false&&s.nextStartCharacter===s.excerpt.length));
 assert.ok(estimateTokens(packed)<=4096);
});

test('both attachment and directory inputs retain the complete workbook inventory beyond truncated text',async t=>{
 const root=await scratch(t),docs=join(root,'docs'),path=join(docs,'ten.xlsx');await mkdir(docs);await writeFile(path,tenSheets());
 const extracted=await parseDocument(tenSheets(),'.xlsx');
 assert.equal(extracted.workbook.sheetCount,10);
 assert.equal(extracted.workbook.sheets.at(-1).state,'hidden');
 const attached=await readAttachments([path],join(root,'run'));
 const full=workspaceFacts(attached,{tokenBudget:sourceTokenBudget()}).files[0];
 assert.equal(full.textComplete,true);assert.match(full.excerpt,/工作表10/);
 const limited=workspaceFacts(attached,{tokenBudget:3000}).files[0];
 assert.equal(limited.workbook.sheetCount,10);assert.equal(limited.textComplete,false);
 assert.doesNotMatch(limited.excerpt,/工作表10/);
 assert.equal(limited.workbook.sheets.at(-1).name,'工作表10');
 const directory=await indexProject(docs);await prepareDocuments(directory);
 const facts=documentFacts(directory,{tokenBudget:3000});
 assert.equal(facts.files[0].workbook.sheetCount,10);
 assert.ok(projectCoverage(directory).incomplete.includes('ten.xlsx'));
});

test('read_file can finish a long single line without dropping text at page boundaries',async t=>{
 const root=await scratch(t),content='开头'+('xyz汉字'.repeat(6000))+'TAIL';
 await writeFile(join(root,'long.txt'),content);
 const snapshot=await indexProject(root),evidence=[];
 let args={path:'long.txt',lineCount:1},text='',calls=0;
 do{
  const page=await projectTool('read_file',args,snapshot,evidence,undefined,undefined,{maxTokens:1024});
  text+=page.text;calls++;if(!page.hasMore)break;
  assert.equal(page.nextStartLine,1);assert.ok(page.nextStartCharacter>Number(args.startCharacter||0));
  args={...args,startLine:page.nextStartLine,startCharacter:page.nextStartCharacter};
 }while(calls<100);
 assert.equal(text,content);assert.ok(calls>1&&calls<100);
 assert.deepEqual(projectCoverage(snapshot).incomplete,[]);
 const attachments={files:{'long.txt':{content,lines:1}}},sources=[{id:'E1',path:'long.txt',start:1,end:0}];
 const page=analysisTool('read_file',{evidenceId:'E1'},attachments,sources,{maxTokens:1024});
 assert.equal(page.hasMore,true);assert.equal(page.endLine,1);
 const second=analysisTool('read_file',{evidenceId:'E1',startLine:page.nextStartLine,startCharacter:page.nextStartCharacter},attachments,sources,{maxTokens:1024});
 assert.equal(second.startOffset,page.endOffset);
});

test('attachment metadata, old snapshots and paged tools agree on the last CSV line',async t=>{
 const root=await scratch(t),path=join(root,'sales.csv');
 await writeFile(path,'月份,数量\r\n5月,137\r\n6月,218\r\n7月,326\r\n');
 const snapshot=await readAttachments([path],root,new AbortController().signal);
 const file=Object.values(snapshot.files)[0];
 assert.equal(snapshot.attachments[0].lines,4);
 assert.equal(file.lines,4);
 file.lines=5; // historical snapshots counted the trailing newline twice
 const facts=workspaceFacts(snapshot);
 assert.equal(facts.files[0].totalLines,4);
 assert.equal(facts.evidence[0].totalLines,4);
 assert.equal(facts.files[0].end,4);
 const last=analysisTool('read_file',{evidenceId:'E1',startLine:4},snapshot,facts.evidence);
 assert.equal(last.totalLines,4);
 assert.equal(last.endLine,4);
 assert.equal(last.hasMore,false);
 assert.throws(()=>readTextPage(file.content,{startLine:5}),/共 4 行/);
 assert.equal(readTextPage('a\n\nb\n').totalLines,3);
});

test('line pagination advances over separators and rejects invalid positions',()=>{
 const content='first\nsecond\nthird';
 const first=readTextPage(content,{lineCount:1});assert.equal(first.text,'first');assert.equal(first.nextStartLine,2);assert.equal(first.nextStartCharacter,0);
 const second=readTextPage(content,{startLine:first.nextStartLine,lineCount:1});assert.equal(second.text,'second');assert.equal(second.nextStartLine,3);
 assert.equal(readTextPage('first\n',{lineCount:1}).hasMore,false);
 assert.throws(()=>readTextPage(content,{startLine:10}));assert.throws(()=>readTextPage(content,{startCharacter:100}));
});

test('old read text is archived before it can consume the model context; latest page stays intact',()=>{
 const results=[{result:{text:'old'.repeat(5000)}},{result:{text:'LATEST'}}];
 compactReadHistory(results,1024);assert.equal(results[0].result.compacted,true);assert.equal(results[1].result.text,'LATEST');
});

test('the actual generation payload includes every worksheet for a workbook larger than the previous preview',async t=>{
 const root=await scratch(t),path=join(root,'ten.xlsx');await writeFile(path,tenSheets());let calls=0;
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'这份文件有多少工作表？',config:{contextWindowTokens:32768,maxTokens:4096}},join(root,'runs'),()=>{},
  {provider:{generate:async(_instruction,payload)=>{calls++;assert.equal(payload.sourceTexts[0].workbook.sheetCount,10);assert.equal(payload.sourceTexts[0].textComplete,true);assert.match(payload.sourceTexts[0].excerpt,/工作表10/);return {answer:'共10张工作表。'};}}});
 const state=await run.execute();assert.equal(state.status,'completed',state.error);assert.equal(calls,1);
});

test('output recovery reuses the complete batch results and increases the final answer allowance',async t=>{
 const root=await scratch(t),path=join(root,'long.txt');
 const input='x'.repeat(68000)+'\n最后一行 12345';
 await writeFile(path,input);
 const fragments=[],answers=[];
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'总结这个文件',config:{contextWindowTokens:32768,maxTokens:4096,protocol:'chat'}},join(root,'runs'),()=>{},
  {provider:{generate:async(instruction,payload,_signal,_delta,options)=>{
   assert.ok(estimateTokens({instruction,...payload})+options.maxTokens<=32768);
   if(payload.documentBatch){
     fragments.push(...payload.sourceTexts.map(s=>s.excerpt));
     return {answer:'批次'+payload.documentBatch.index};
   }
   assert.deepEqual(payload.documentSummaries,['批次1','批次2']);
   answers.push(options.maxTokens);
   if(answers.length===1)throw Object.assign(new Error('truncated'),{code:'MODEL_OUTPUT_TRUNCATED'});
   return {answer:'已汇总两批。'};
  }}});
 const state=await run.execute();assert.equal(state.status,'completed',state.error);
 assert.deepEqual(answers,[4096,8192]);assert.equal(fragments.join(''),input);
 assert.equal(state.evidence[0].textComplete,true);
});

test('oversized output defaults do not leave a zero source allowance, even on the wire',async t=>{
 const root=await scratch(t),path=join(root,'a.txt');await writeFile(path,'内容完整');
 assert.ok(sourceTokenBudget({maxTokens:65536})>0);
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'请总结',config:{maxTokens:65536}},join(root,'runs'),()=>{},
  {provider:{generate:async(_instruction,payload,_signal,_delta,options)=>{
    assert.equal(options.maxTokens,8192);
    assert.equal(payload.sourceTexts[0].excerpt,'内容完整');
    return {answer:'完成'};
  }}});
 const state=await run.execute();assert.equal(state.status,'completed',state.error);
 assert.equal(state.documentWindows[0].estimated,true);
});

test('incomplete batches never yield a final answer or claim complete coverage',async t=>{
 const root=await scratch(t),path=join(root,'long.txt');await writeFile(path,'正文内容'.repeat(18000));
 const run=new AgentRun({mode:'rwkv',sourceMode:'directory',workspace:root,question:'总结这个文件',config:{maxTokens:4096}},await scratch(t),()=>{},
  {provider:{generate:async(_instruction,payload)=>{
    assert.ok(payload.documentBatch);
    return payload.documentBatch.index===1?{answer:'第一批'}:{tool:'calculator'};
  }}});
 const state=await run.execute();
 assert.match(state.error,/未返回有效摘要/);
 assert.equal(state.answer,'');assert.deepEqual(state.coverage.incomplete,['long.txt']);
});

test('model discovery uses reported context only for the requested endpoint and model, explicit settings win',async t=>{
 const {createServer}=await import('node:http');
 const {once}=await import('node:events');
 const {resolveDocumentWindow}=await import('../src/connection.mjs');
 const requests=[];
 const server=createServer((req,res)=>{
   requests.push(req.url);
   res.end(JSON.stringify({data:[{id:'other',context_length:98304},{id:'qwen',context_length:32768},{id:'rwkv'}]}));
 });
 server.listen(0,'127.0.0.1');await once(server,'listening');t.after(()=>server.close());
 const signal=new AbortController().signal;
 const config={model:'qwen',baseUrl:'http://127.0.0.1:'+server.address().port+'/v1',protocol:'chat'};
 const manual={...config,contextWindowTokens:16384};
 await resolveDocumentWindow(manual,signal);
 assert.equal(manual.contextWindowTokens,16384);assert.equal(requests.length,0);
 await resolveDocumentWindow(config,signal);
 assert.equal(config.contextWindowTokens,32768);
 const unknown={model:'rwkv',baseUrl:config.baseUrl};
 await resolveDocumentWindow(unknown,signal);
 assert.equal(unknown.contextWindowTokens,undefined);
 assert.deepEqual(requests,['/v1/models']);
});

test('36 parsed paths, 14 distinct documents, oversized saved output, all delivered in one request',async t=>{
 const root=await scratch(t);
 const files={},index={},inputHashes={};
 for(let i=0;i<36;i++){
   const path='folder/'+i+'.txt',key=String(i%14);
   files[path]={content:key+'测试'.repeat(250),hash:key,lines:1};
   inputHashes[path]=key;index[path]={type:'file',readable:true};
 }
 const reuseSnapshot=join(root,'inputs.snapshot.json');
 await writeFile(reuseSnapshot,JSON.stringify({root,project:true,workspaceKind:'documents',index,files,inputHashes,warnings:[]}));
 const calls=[];
 const config={model:'local',executionLocation:'edge',baseUrl:'http://127.0.0.1:7861/v1',contextWindowTokens:32768,maxTokens:65536};
 const run=new AgentRun({mode:'rwkv',workspace:root,reuseSnapshot,config,routing:{mode:'edge',deviceOnly:true,edge:config},question:'分析表格'},join(root,'runs'),()=>{});
 run.router.provider=()=>({config,generate:async(instruction,payload,_signal,_delta,options)=>{
   calls.push(options.maxTokens);
   assert.ok(estimateTokens({instruction,...payload})+options.maxTokens<32768);
   assert.equal(payload.sourceTexts.length,14);
   assert.ok(payload.sourceTexts.every(s=>s.textComplete&&s.excerpt===files[s.path].content));
   assert.equal(new Set(payload.project.coverage.duplicates.flat()).size,36);
   return {answer:'汇总成功'};
 }});
 const state=await run.execute();
 assert.equal(state.status,'completed',state.error);assert.deepEqual(calls,[8192]);
 assert.equal(state.coverage.covered,36);assert.equal(state.coverage.reused.length,22);
 assert.equal(state.coverage.provided,14);
});

test('very large workbook inventory is paged along with all rows, without splitting unicode',async ()=>{
 const {documentPayload}=await import('../src/document-analysis.mjs');
 const sheets=Array.from({length:1200},(_,i)=>({name:'标签页'+i,startLine:i+1,endLine:i+1}));
 const content='📒账单'.repeat(18000);
 const snapshot={files:{book:{content}}};
 const source={path:'book',id:'E1',totalLines:1,totalCharacters:content.length,workbook:{sheetCount:sheets.length,sheets}};
 const inventory=[],texts=[];
 const result=await documentPayload({snapshot,configs:[{contextWindowTokens:16384,maxTokens:4096}],instruction:'分析',
   payload:{question:'分析',warnings:[],evidence:[source],sourceTexts:[source]},delivered:()=>{},
   summarize:async part=>{
     for(const record of part.sourceTexts){
       if(record.sheetInventory)inventory.push(...record.sheetInventory);
       if(record.excerpt){assert.ok(record.excerpt.isWellFormed());texts.push(record.excerpt);}
     }
     return '批次完成';
   }});
 assert.ok(result.batchCount>1);
 assert.deepEqual(inventory,sheets);assert.equal(texts.join(''),content);
});

test('unfinished Qwen document Markdown retries only the answer, without repeating completed tools',async t=>{
 const root=await scratch(t),path=join(root,'doc.txt');await writeFile(path,'统计记录');
 const {unfinishedReport}=await import('../src/document-analysis.mjs');
 const report='## 综合结论\n'+'| 值 | 123 |\n'.repeat(40);
 assert.equal(unfinishedReport(report+'- **但备注标注'),true);
 assert.equal(unfinishedReport(report+'- **备注**：完整。'),false);
 assert.equal(unfinishedReport(report+'- 各行'),true);
 assert.equal(unfinishedReport(report+'| 各行 | 已验证 |'),false);
 assert.equal(unfinishedReport(report+'```'),false);
 assert.equal(unfinishedReport('## 结论\n**合同明细**：部分记录中INV-0004标注'),true);
 assert.equal(unfinishedReport('## 结论\n**合同明细**：已完成记录标注'),false);
 assert.equal(unfinishedReport('## 结论\n**合同明细**：部分记录中INV-0004标注为待复核。'),false);
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'分析',config:{model:'qwen4-35b-a3b',protocol:'chat'}},join(root,'runs'),()=>{},
  {provider:{generate:async(instruction,payload,signal,onDelta,options)=>{
   if(!payload.toolResults.length)return {tool:'calculator',arguments:{expression:'10*12'}};
   if(!options.retryStalledJson)return {answer:report+'**核算验证：** 经 calculator 逐笔核算，所有 10 笔记录的'};
   assert.match(instruction,/不要再请求工具/);assert.equal(payload.toolResults[0].result.result,120);
   return {answer:'已核实，合计 120。'};
  }}});
 const state=await run.execute();
 assert.equal(state.status,'completed',state.error);assert.equal(state.answer,'已核实，合计 120。');
 assert.equal(state.traces.filter(t=>t.name==='calculator').length,1);
});

test('digit-heavy rows are budgeted per digit and reach the final row without gaps',async t=>{
 const root=await scratch(t),path=join(root,'finance.csv');
 const input=Array.from({length:1503},(_,i)=>`${i+1},${'0123456789'.repeat(12)},${i}.50`).join('\n');
 assert.equal(estimateTokens('0123456789'),10);
 await writeFile(path,input);
 const pieces=[];
 const state=await new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'总结',config:{contextWindowTokens:32768}},join(root,'runs'),()=>{},
  {provider:{generate:async(_,p)=>{
    if(p.documentBatch){
      const chunk=p.sourceTexts[0];
      assert.ok(chunk.excerpt.length<30000);
      assert.equal(chunk.startOffset,pieces.join('').length);
      pieces.push(chunk.excerpt);
    }
    return {answer:'已归纳。'};
  }}}).execute();
 assert.equal(state.status,'completed',state.error);
 assert.equal(state.evidence[0].textComplete,true);
 assert.ok(pieces.join('')===input);
});

test('context rejection repacks full requests and splits a failed long line, retrying summary truncation within the window',async t=>{
 const root=await scratch(t),path=join(root,'a.txt');
 const input='📑'.repeat(2400)+'最后一笔';
 await writeFile(path,input);
 const fragments=[],limits=[];
 const contextError=()=>Object.assign(Error('上下文超限'),{code:'MODEL_CONTEXT_EXCEEDED'});
 let rejected=false;
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'分析',config:{contextWindowTokens:32768}},join(root,'runs'),()=>{},
  {provider:{generate:async(_,p,_signal,_delta,opts)=>{
    if(!p.documentBatch && !p.documentSummaries) throw contextError();
    if(p.documentBatch){
      const chunk=p.sourceTexts[0];
      if(p.documentBatch.index===2 && !rejected){rejected=true;throw contextError();}
      if(p.documentBatch.index===1){
        limits.push(opts.maxTokens);
        if(limits.length===1)throw Object.assign(Error('输出超限'),{code:'MODEL_OUTPUT_TRUNCATED'});
      }
      assert.ok(chunk.excerpt.isWellFormed());
      assert.equal(chunk.startOffset,fragments.join('').length);
      fragments.push(chunk.excerpt);
      return {answer:'分批完成'};
    }
    assert.equal(p.batchCount,fragments.length);
    return {answer:'已汇总。'};
  }}});
 const state=await run.execute();
 assert.equal(state.status,'completed',state.error);
 assert.ok(rejected);
 assert.deepEqual(limits,[1024,2048]);
 assert.ok(fragments.join('')===input);
 assert.equal(state.evidence[0].textComplete,true);
});

test('repeated input overflow has bounded retries and never marks rejected text delivered',async t=>{
 const root=await scratch(t),path=join(root,'long.txt');
 await writeFile(path,'abc'.repeat(35000));
 let calls=0;
 const state=await new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'分析',config:{contextWindowTokens:32768}},join(root,'runs'),()=>{},
  {provider:{generate:async()=>{
    calls++;
    throw Object.assign(Error('上下文超限'),{code:'MODEL_CONTEXT_EXCEEDED'});
  }}}).execute();
 assert.equal(calls,4);
 assert.equal(state.status,'failed');
 assert.equal(state.evidence[0].providedCharacters,0);
});
