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

test('output recovery reserves the larger answer allowance before selecting the next document fragment',async t=>{
 const root=await scratch(t),path=join(root,'long.txt');await writeFile(path,'x'.repeat(40000));const lengths=[];
 const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question:'总结这个文件',config:{contextWindowTokens:32768,maxTokens:4096,protocol:'chat'}},join(root,'runs'),()=>{},
  {provider:{generate:async(_instruction,payload,_signal,_delta,options)=>{
   lengths.push(payload.sourceTexts[0].providedCharacters);
   if(lengths.length===1)throw Object.assign(new Error('truncated'),{code:'MODEL_OUTPUT_TRUNCATED'});
   assert.equal(options.maxTokens,8192);assert.equal(payload.sourceTexts[0].textComplete,false);return {answer:'仅总结已提供片段。'};
  }}});
 const state=await run.execute();assert.equal(state.status,'completed',state.error);assert.equal(lengths.length,2);assert.ok(lengths[1]<lengths[0]);
});
