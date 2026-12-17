import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,rm,readFile,writeFile,mkdir} from 'node:fs/promises';
import {randomUUID} from 'node:crypto';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {zipSync,unzipSync,strToU8} from 'fflate';
import {AgentRun} from '../src/engine.mjs';
import {InferenceRouter} from '../src/inference-routing.mjs';
import {inspectAttachment,parseDocument} from '../src/attachments.mjs';
import {createDeliverables} from '../src/deliverables.mjs';
import {artifact,attachImage} from '../src/artifact-preview.mjs';
import {conversationContext} from '../src/conversation.mjs';

async function setup(t){
 const root=await mkdtemp(join(tmpdir(),'buddy-p0-'));
 t.after(()=>rm(root,{recursive:true,force:true}));
 return root;
}
const edge={model:'qwen',baseUrl:'http://127.0.0.1:8041/v1',protocol:'chat'};
const cloud={model:'hosted',executionLocation:'cloud',baseUrl:'https://example.invalid/v1'};
const route={deviceOnly:true,edge,cloud};
const members=['a','b','c'].map(id=>({id,name:id,prompt:'分析',...(id==='c'?{dependsOn:['b']}: {})}));
const team={name:'组',speakingMode:'parallel',members};
const command={question:'分析数据',team,config:edge,mode:'rwkv',sourceMode:'text',routing:{...route,mode:'edge'}};

test('desktop isolation locks project, custom terms and all downstream steps',async t=>{
 const root=await setup(t);
 for(const extra of [{project:{root,authorized:false}},{persona:{...members[0],route:'edge'}},{team:{...team,members:[{...members[0],route:'edge'},members[1]]}}]){
  const run=new AgentRun({...command,team:null,...extra,routing:{...route,mode:'cloud'}},root,()=>{});
  for(const stage of ['analysis','ocr','html'])assert.equal((await run.router.select(stage)).location,'edge');
 }
 const router=new InferenceRouter({...route,mode:'cloud',sensitiveWords:['财报']},{});
 assert.equal((await router.select('analysis',{sourceTexts:['财报']})).location,'edge');
 const lan={...edge,baseUrl:'http://192.168.0.2:8000/v1'};
 await assert.rejects(new InferenceRouter({...route,mode:'edge',edge:lan},{}).select('analysis'));
 const mixed=new InferenceRouter({...route,mode:'hybrid'},{});
 assert.equal((await mixed.select('analysis',{member:{route:'cloud'}})).location,'cloud');
});
test('offline takeover aborts cloud work and records a pending task with the partial answer',async t=>{
 const events=[];
 const run=new AgentRun({...command,team:null,routing:{...route,mode:'cloud'}},await setup(t),e=>events.push(e));
 run.router.provider('cloud').generate=async(i,p,s,delta)=>{delta(16,'{"answer":"已产生内容',{generation:{completionTokens:5}});throw Error('模型服务连接失败');};
 await run.execute();
 assert.equal(run.state.status,'pending');
 assert.ok(run.signal.aborted);
 assert.equal(run.state.traces.at(-1).location,'cloud');
 assert.ok(events.some(e=>e.type==='routing.offline'));
 assert.match(run.state.draft,/已产生内容/);
});
test('failures block dependent roles and host, local retry preserves independent results',async t=>{
 const root=await setup(t);
 async function execute(prev){
 const ran=[];
 const run=new AgentRun({...command,resumeTeam:prev,retryRole:prev?'b':undefined},root,()=>{});
 run.router.provider('edge').generate=async(i,p,s,delta)=>{
   ran.push(p.member.id);
   if(!prev&&p.member.id==='b')throw Error('角色执行出错');
   if(p.member.id==='c')assert.equal(p.discussion[0].name,'b');
   if(p.member.id==='host')assert.equal(p.discussion.length,3);
   delta(5,'', {generation:{source:'usage',promptTokens:8,completionTokens:3}});
   return {answer:'完成'+p.member.id};
 };
 await run.execute();
 return [run.state,ran];
 }
 const [first,calls]=await execute();
 assert.deepEqual(calls.sort(),['a','b']);assert.equal(first.status,'partial');
 assert.deepEqual(first.messages.find(m=>m.roleId==='c').blockedBy,['b']);
 assert.deepEqual(first.messages.find(m=>m.roleId==='host').blockedBy,['b','c']);
 assert.equal(first.messages.at(-1).status,'blocked');
 const [next,retries]=await execute(first);
 assert.deepEqual(retries,['b','c','host']);assert.equal(next.status,'completed');
 assert.equal(next.messages[0].reusedFrom,first.id);
 assert.equal(next.traces.filter(r=>r.location==='edge').length,3);
 first.messages.find(m=>m.roleId==='a').status='failed';
 const [pending,isolated]=await execute(first);
 assert.deepEqual(isolated,['b','c']);
 assert.equal(pending.status,'partial');
 assert.equal(pending.messages.find(m=>m.roleId==='a').status,'failed');
});
test('clarification remains in the follow-up context instead of a false completion',async t=>{
 const run=new AgentRun({...command,team:null},await setup(t),()=>{});
 run.router.provider('edge').generate=async()=>({clarification:'请选择期间'});
 await run.execute();
 assert.equal(run.state.status,'pending');
 assert.equal(conversationContext(run.state,()=>null,{...command,question:'十一月'}).turns.at(-1).answer,'请选择期间');
});
test('PPTX inspection parses actual slides in numeric order and rejects corruption',async t=>{
 const root=await setup(t);
 const source=n=>strToU8('<p:sld xmlns:p="p" xmlns:a="a"><a:p><a:t>第'+n+'段</a:t></a:p></p:sld>');
 const bytes=zipSync({'ppt/slides/slide10.xml':source(10),'ppt/slides/slide2.xml':source(2)});
 const path=join(root,'slides.pptx');
 await writeFile(path,bytes);
 assert.equal((await inspectAttachment(path)).size,bytes.length);
 assert.match((await parseDocument(bytes,'.pptx',new AbortController().signal)).content,/第2段[\s\S]*第10段/);
 await writeFile(path,'invalid');await assert.rejects(inspectAttachment(path));
});
test('document and PDF previews, workbook sheets, version guard, zip and conflict copies',async t=>{
 const root=await setup(t),id=randomUUID(),dir=join(root,id);
 const {files}=await createDeliverables([{name:'sales.xlsx',sheets:[{name:'X',rows:[[15]]},{name:'Y',rows:[[16]]}]},{name:'report.docx',content:'# Title\nBody'},{name:'report.pdf',content:process.platform==='win32'?'# 营收\n营业额 1234':'# Sales\n1234'},{name:'code.py',content:'print(123)'}],dir,new AbortController().signal);
 const call=(i,options)=>artifact(root,{id,deliverables:files},{fileId:files[i].id,...options});
 const x=await call(0);assert.equal(x.sheets[1].rows[0][0],'16');
 for(const i of [1,2]) assert.equal((await readFile((await call(i)).pdf)).subarray(0,4).toString(),'%PDF');
 const zip=join(root,'all.zip');await call(0,{action:'zip',path:zip});
 assert.equal(Object.keys(unzipSync(await readFile(zip))).length,4);
 const dest=await setup(t);await mkdir(join(dest,'test'));
 const opts={action:'save',directory:join(dest,'test')};
 const saved=await call(3,opts);assert.ok((await call(3,opts)).exists);
 assert.notEqual((await call(3,{...opts,conflict:'both'})).path,saved.path);
 await writeFile(files[3].path,'changed');await assert.rejects(call(3),/版本/);
});

test('user selected images are versioned with their turn and invalid images are rejected',async t=>{
 const root=await setup(t), id=randomUUID(),source=join(root,'source.png');
 await mkdir(join(root,id));const run={id,status:'completed',deliverables:[]};
 await writeFile(source,'bad');
 assert.throws(()=>attachImage(root,run,source),/PNG/);
 await writeFile(source,Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE5kAAAAASUVORK5CYII=','base64'));
 const file=attachImage(root,run,source);
 const state=JSON.parse(await readFile(join(root,id,'run.json')));
 assert.equal((await artifact(root,state,{fileId:file.id})).image,file.path);
 assert.throws(()=>attachImage(root,state,source),/已有/);
});

test('sequential retries do not run or summarize blocked experts',async t=>{
 const root=await setup(t);
 async function attempt(prev){
   const calls=[];
   const run=new AgentRun({...command,team:{...team,speakingMode:'sequential'},resumeTeam:prev,retryRole:prev?'b':undefined},root,()=>{});
   run.router.provider('edge').generate=async(_,p)=>{
     calls.push(p.member.id);
     if(!prev&&p.member.id==='b')throw Error('failed');
     return {answer:'ok'};
   };
   await run.execute();
   return [run.state,calls];
 }
 const [first,calls]=await attempt();
 assert.deepEqual(calls,['a','b']);
 assert.deepEqual(first.messages.map(m=>m.status),['completed','failed','blocked','blocked']);
 const [next,retry]=await attempt(first);
 assert.deepEqual(retry,['b','c','host']);
 assert.equal(next.status,'completed');
 first.messages[0].status='failed';
 const [blocked,skipped]=await attempt(first);
 assert.deepEqual(skipped,[]);
 assert.equal(blocked.status,'partial');
 assert.equal(blocked.messages.at(-1).status,'blocked');
});

test('A4 Word and PDF use the same page breaks and preserve headings and original version',async t=>{
 const root=await setup(t),id=randomUUID(),dir=join(root,id);
 const content='# Sales\nA & B\n<!-- pagebreak -->\n## Next\n'+('Row 1\n'.repeat(60))+'End';
 const {files}=await createDeliverables([{name:'memo.docx',content},{name:'memo.pdf',content}],dir,new AbortController().signal);
 const xml=Buffer.from(unzipSync(await readFile(files[0].path))['word/document.xml']).toString();
 assert.match(xml,/Heading2/);
 assert.match(xml,/w:lineRule="exact"/);
 assert.match(xml,/A &amp; B/);
 assert.equal((xml.match(/<w:pageBreakBefore\/>/g)||[]).length,2);
 for(const f of files){
   const {pdf}=await artifact(root,{id,deliverables:files},{fileId:f.id});
   assert.equal((String((await readFile(pdf)).toString('latin1')).match(/\/Type \/Page\b/g)||[]).length,3);
 }
 await writeFile(files[0].path,'tampered');
 for(const action of ['preview','save','open'])await assert.rejects(artifact(root,{id,deliverables:files},{fileId:files[0].id,action,directory:root}),/版本/);
});

test('workbook preview reads cached formula values including zero, without running formulas',async t=>{
 const {default:ExcelJS}=await import('exceljs');
 const {createHash}=await import('node:crypto');
 const root=await setup(t),id=randomUUID(),dir=join(root,id,'outputs');
 await mkdir(dir,{recursive:true});
 const wb=new ExcelJS.Workbook(),sheet=wb.addWorksheet('Totals');
 sheet.getCell('A1').value={formula:'1-1',result:0};
 sheet.getCell('B1').value={formula:'1+3',result:4};
 sheet.getCell('C1').value={formula:'NOW()'};
 const bytes=await wb.xlsx.writeBuffer();
 const file={name:'test.xlsx',format:'xlsx',id:'test',hash:createHash('sha256').update(bytes).digest('hex')};
 await writeFile(join(dir,file.name),bytes);
 const view=await artifact(root,{id,deliverables:[file]},{fileId:file.id});
 assert.deepEqual(view.sheets[0].rows[0],['0','4','无缓存计算值']);
});

test('directed revision retains unrelated work and refreshes reverse-order downstream dependencies',async t=>{
 const root=await setup(t);
 const chain={...team,members:[{...members[2],dependsOn:['b']},{...members[1],dependsOn:['a']},members[0],{id:'d',name:'d',prompt:'继续'}]};
 async function runOnce(previous){
   const run=new AgentRun({...command,team:chain,question:previous?'@a 修改':'分析',resumeTeam:previous},root,()=>{});
   const called=[];
   run.router.provider('edge').generate=async(_,p)=>{
     called.push(p.member.id);
     return {answer:p.member.id+(previous?'v2':'v1')};
   };
   await run.execute();
   assert.equal(run.state.status,'completed',run.state.error);
   return [run.state,called];
 }
 const [first]=await runOnce();
 const [next,calls]=await runOnce(first);
 assert.deepEqual(calls,['a','b','c','host']);
 assert.equal(next.messages.find(m=>m.roleId==='d').reusedFrom,first.id);
 assert.equal(next.messages.find(m=>m.roleId==='d').content,'dv1');
 assert.equal(next.answer,'hostv2');
 assert.equal(first.answer,'hostv1');
});
