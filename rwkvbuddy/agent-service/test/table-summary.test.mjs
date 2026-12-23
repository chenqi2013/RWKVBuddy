import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import XLS from 'xlsx';
import { AgentRun } from '../src/engine.mjs';
import { documentPayload,markDelivered } from '../src/document-analysis.mjs';
import { documentCatalog } from '../src/source-context.mjs';
import { summarizeTable,monthlyTable } from '../src/table-summary.mjs';
import { InferenceRouter } from '../src/inference-routing.mjs';

const question='分析这些表格中的关键数据、变化趋势和异常，整理结论。';
const csv='billMonth,amountMoney,category,currencytype,remark\n'+
  '2025-02,-0.10,A,CNY,"a,b"\n2025-01,9007199254740993.01,B,CNY,"x""y"\n2025-02,0,A,CNY,\n';
const analyze=(content=csv,q=question)=>summarizeTable(q,{id:'E1',path:'statement.csv'},{content});

test('local overview uses exact decimal sums, period order and stable original row numbers',()=>{
  const data=analyze();
  assert.deepEqual(data.all,{count:3,positive:'9007199254740993.01',negative:'-0.10',zeroCount:1,net:'9007199254740992.91'});
  assert.deepEqual(data.byMonth.map(r=>r.month),['2025-01','2025-02']);
  assert.equal(data.byCategory[0].net,'-0.10');
  assert.equal(data.topAbs[0].ref,3);
  assert.match(monthlyTable(data),/\| 3 \| 2025-01 \| 9007199254740993.01 \|/);
  assert.ok(!JSON.stringify(data).includes('a,b'));
  const sales=analyze('日期,区域,销售额,成本\n2025-01-01,华东,100,60.05','请分析这些表格中的关键指标、变化趋势和异常数据，并注明分析依据。');
  assert.equal(sales.all.difference,'39.95');
  assert.equal(sales.byCategory[0].category,'华东');
});

test('ambiguous sheets, filters, audits, currencies and invalid rows keep full-document handling',()=>{
  for(const q of ['检查所有流水','逐行分析趋势和异常','分析这些表格中大客户A的变化趋势','分析 2025-02 数据','按原始明细审核','分析并查重','结合上个回答分析']){
    assert.equal(analyze(csv,q),undefined,q);
  }
  for(const input of [csv.replace('CNY','EUR'),csv.replace('CNY',''),csv.replace('-0.10','-0.001'),
    csv.replace('-0.10',''),csv.replace('2025-01','2025-13'),csv.replace('A,CNY','合计,CNY'),
    csv.replace('A,CNY','A,x,CNY'),csv.replace('"a,b"','"a,b'),csv.replace('remark','amount'),
    csv.replace('2025-01','2025-02-29'),csv.replace('billMonth','id')]){
    assert.equal(analyze(input),undefined);
  }
});

test('finance routing recognizes unnamed monthly amount tables before reducing them',()=>{
  for(const input of [csv,'月份,金额\n2025-01,20','date,amount\n2025-01,1']){
    const router=new InferenceRouter({mode:'edge',edge:{baseUrl:'http://127.0.0.1:8041/v1',model:'qwen4'}},{conversationId:'t'});
    router.protect(input);
    assert.match(router.edgeLock,/财务/);
  }
});

async function scratch(t){
  const root=await mkdtemp(join(tmpdir(),'buddy-table-test-'));
  t.after(()=>rm(root,{recursive:true,force:true}));
  return root;
}
for(const ext of ['xls','xlsx','csv','tsv']){
  test(ext+' overview sends only aggregates and appends exact tables in the saved answer',async t=>{
    const root=await scratch(t),file=join(root,'statement.'+ext);
    const rows=[['billMonth','category','amountMoney','note'],...Array.from({length:1502},(_,i)=>
      ['2025-'+(i%2?'01':'02'),'TRANSFER',i===1501?'-1234.01':'0.01','private-raw-text'])];
    if(ext.startsWith('xls')){
      const book=XLS.utils.book_new();
      XLS.utils.book_append_sheet(book,XLS.utils.aoa_to_sheet(rows),'Sheet1');
      await writeFile(file,XLS.write(book,{type:'buffer',bookType:ext}));
    }else await writeFile(file,rows.map(row=>row.join(ext==='tsv'?'\t':',')).join('\n'));
    let calls=0;
    const directory=ext==='csv';
    const run=new AgentRun({mode:'rwkv',sourceMode:directory?'directory':'files',workspace:root,selectedFiles:[file],
      question,config:{contextWindowTokens:32768}},await scratch(t),()=>{},{provider:{generate:async(instruction,payload)=>{
        calls++;
        assert.match(instruction,/本机已逐行精确核算/);
        assert.equal(payload.tableSummary.all.net,'-1219.00');
        assert.equal(payload.tableSummary.topAbs[0].ref,1503);
        assert.equal(JSON.stringify(payload).includes('private-raw-text'),false);
        return {answer:'这是分析结论。'};
      }}});
    const state=await run.execute();
    assert.equal(state.status,'completed',state.error);
    assert.equal(calls,1);
    assert.equal(state.webpageRecommendation,true);
    assert.equal(state.evidence[0].localStatistics.rows,1502);
    assert.equal(state.evidence[0].providedCharacters,0);
    assert.equal(state.evidence[0].textComplete,false);
    if(directory)assert.equal(state.coverage.partial,false);
    assert.match(state.answer,/\| 合计 \| 1502 \| 15.01 \| -1234.01 \| -1219.00 \|/);
    assert.match(state.report,/本机逐行统计 1502 条记录/);
  });
}

const ledger='billMonth,amountMoney,category,remark\n'+'2025-02,1.01,A,PRIVATE_LEDGER\n'.repeat(1200);
const members=[{id:'finance',name:'财务分析师',prompt:'分析金额变化。'},
  {id:'risk',name:'风险评估师',prompt:'分析异常线索。'}];
for(const [sourceMode,speakingMode,prefix] of [
  ['directory','assigned',''],['files','parallel',''],['files','sequential','@全体：'],
  ['files','assigned','@财务分析师：']
]){
  test(`team ${speakingMode} ${sourceMode} ${prefix} shares exact statistics and appends monthly rows only once`,async t=>{
    const root=await scratch(t),file=join(root,'bank.csv');
    const input=['billMonth,amountMoney,'+Array.from({length:24},(_,i)=>'note'+i).join(','),
      ...Array.from({length:1502},(_,i)=>[new Date(Date.UTC(2025,i%13)).toISOString().slice(0,7),
        i===1501?'-1234.01':'0.01',...Array(24).fill('PRIVATE_LEDGER')].join(','))].join('\n');
    await writeFile(file,input);
    const folder=sourceMode==='directory';
    if(folder){
      await writeFile(join(root,'copy.csv'),input);
      await writeFile(join(root,'notes.txt'),'其他资料');
    }
    const calls=[],stats=new Set();
    const state=await new AgentRun({mode:'rwkv',sourceMode,workspace:root,selectedFiles:[file],
      team:{name:'财务团队',speakingMode,members},question:prefix+question,config:{contextWindowTokens:32768}},
      await scratch(t),()=>{},{provider:{generate:async(instruction,p)=>{
        assert.equal(p.documentBatch,undefined);
        assert.ok(!JSON.stringify(p).includes('PRIVATE_LEDGER'));
        if(p.members){
          assert.deepEqual(p.localTables.map(s=>[s.rows,s.months]),[[1502,13]]);
          return {assignments:p.members.map(m=>({roleId:m.id,task:'分析趋势和异常。'}))};
        }
        assert.match(instruction,/member.prompt/);
        const data=folder?p.tableSummaries[0]:p.tableSummary;
        assert.equal(data.all.net,'-1219.00');
        assert.equal(data.byMonth.length,13);
        stats.add(data);
        if(folder)assert.deepEqual(p.sourceTexts.map(s=>s.excerpt),['其他资料']);
        calls.push([p.member.id,p.finalSpeaker,p.discussion.length]);
        return {answer:p.member.name+'的分析结论。'};
      }}}).execute();
    assert.equal(state.status,'completed',state.error);
    assert.deepEqual(calls,prefix.includes('财务分析师')?[['finance',true,0]]:
      [['finance',false,0],['risk',false,speakingMode==='sequential'?1:0],['host',true,2]]);
    assert.equal(stats.size,1);
    assert.equal(state.messages.map(m=>m.content).join('').match(/本机逐行统计 ·/g)?.length,1);
    assert.match(state.answer,/合计 \| 1502 \| 15.01 \| -1234.01 \| -1219.00/);
    if(folder)assert.equal(state.coverage.covered,3);
  });
}

test('a specialist explicitly tasked with row-level checks retains the original entries',async t=>{
  const file=join(await scratch(t),'bank.csv');
  await writeFile(file,ledger);
  const parts=[];
  const team={name:'核对组',speakingMode:'parallel',members:[members[0],{...members[1],prompt:'逐笔核对交易。'}]};
  const state=await new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[file],team,question,
    config:{contextWindowTokens:32768}},await scratch(t),()=>{},{provider:{generate:async(_,p)=>{
      if(p.documentBatch || p.member.id==='risk'){
        assert.equal(p.tableSummary,undefined);
        parts.push(...p.sourceTexts.map(s=>s.excerpt));
      }else assert.equal(p.tableSummary.all.count,1200);
      return {answer:'分析完毕。'};
    }}}).execute();
  assert.equal(state.status,'completed',state.error);
  assert.equal(state.messages.filter(m=>m.status==='completed').length,3);
  assert.equal(parts.join('').trim()===ledger.trim(),true);
});

for(const sourceMode of ['directory','files']){
  test(sourceMode+' combines two local ledgers, an identical copy and a smaller source without merging accounts',async t=>{
    const root=await scratch(t);
    const paths=['bank.csv','duplicate.csv','other.csv','notes.txt'].map(n=>join(root,n));
    const inputs=[ledger,ledger,ledger.replace('1.01','-1.01'),'其他材料，核查此处 TAIL'];
    await Promise.all(paths.map((p,i)=>writeFile(p,inputs[i])));
    let calls=0;
    const state=await new AgentRun({mode:'rwkv',sourceMode,workspace:root,selectedFiles:paths,question,
      config:{contextWindowTokens:32768}},await scratch(t),()=>{},{provider:{generate:async(instruction,p)=>{
        calls++;
        assert.match(instruction,/综合分析/);
        assert.equal(p.documentBatch,undefined);
        assert.equal(JSON.stringify(p).includes('PRIVATE_LEDGER'),false);
        assert.deepEqual(p.tableSummaries.map(s=>s.all.net).sort(),['1209.98','1212.00']);
        assert.deepEqual(p.sourceTexts.map(s=>s.excerpt),[inputs[3]]);
        return {answer:'分别说明两张表及补充资料。'};
      }}}).execute();
    assert.equal(state.status,'completed',state.error);
    assert.equal(calls,1);
    assert.equal(state.webpageRecommendation,false);
    assert.equal(state.evidence.filter(e=>e.localStatistics && !e.textComplete).length,2);
    assert.equal(state.evidence.filter(e=>e.textComplete).length,1);
    assert.equal(state.answer.match(/本机逐行统计/g).length,2);
    if(sourceMode==='directory'){
      assert.equal(state.coverage.covered,4);
      assert.equal(state.coverage.reused.length,1);
      assert.equal(state.coverage.partial,false);
    }
  });
}

test('over-budget companion documents are batched without rereading ledger rows',async t=>{
  const root=await scratch(t);
  const extra='长文档'.repeat(30000)+'END';
  await writeFile(join(root,'ledger.csv'),ledger);
  await writeFile(join(root,'other.txt'),extra);
  const chunks=[];
  const state=await new AgentRun({mode:'rwkv',sourceMode:'directory',workspace:root,question,
    config:{contextWindowTokens:32768}},await scratch(t),()=>{},{provider:{generate:async(_,p)=>{
      assert.equal(JSON.stringify(p).includes('PRIVATE_LEDGER'),false);
      if(p.documentBatch){
        assert.equal(p.tableSummaries,undefined);
        chunks.push(...p.sourceTexts.map(s=>s.excerpt));
        return {answer:'资料摘要。'};
      }
      assert.equal(p.tableSummaries[0].all.count,1200);
      assert.ok(p.documentSummaries.length>1);
      return {answer:'综合结论。'};
    }}}).execute();
  assert.equal(state.status,'completed',state.error);
  assert.ok(chunks.join('')===extra);
  assert.equal(state.coverage.partial,false);
});

test('a rejected mixed request retains the ledger summary when repacking other sources',async t=>{
  const root=await scratch(t);
  await writeFile(join(root,'ledger.csv'),ledger);
  await writeFile(join(root,'notes.txt'),'背景说明。'.repeat(500));
  let rejected=false;
  const state=await new AgentRun({mode:'rwkv',sourceMode:'directory',workspace:root,question,
    config:{contextWindowTokens:32768}},await scratch(t),()=>{},{provider:{generate:async(_,p)=>{
      assert.equal(JSON.stringify(p).includes('PRIVATE_LEDGER'),false);
      if(p.documentBatch)return {answer:'背景说明。'};
      assert.equal(p.tableSummaries[0].all.count,1200);
      if(!rejected){
        rejected=true;
        throw Object.assign(Error('context'),{code:'MODEL_CONTEXT_EXCEEDED'});
      }
      assert.ok(p.documentSummaries.length);
      return {answer:'综合结论。'};
    }}}).execute();
  assert.equal(state.status,'completed',state.error);
  assert.equal(rejected,true);
  assert.equal(state.coverage.partial,false);
});

test('routed OCR respects the device limit when processing duplicate files',()=>{
  const edge={baseUrl:'http://127.0.0.1:8041/v1',model:'qwen4',concurrency:4};
  const router=new InferenceRouter({mode:'edge',edge},{conversationId:'t'});
  assert.equal(router.documentConcurrency,4);
  router.edge.concurrency=99;
  assert.equal(router.documentConcurrency,4);
  router.edge.inferenceMode='local';
  assert.equal(router.documentConcurrency,1);
});

test('parallel reads are bounded and merge in source order, even with a split and a slow first batch',async()=>{
  const content='数据'.repeat(30000);
  const file={content},snapshot={files:{'a.pdf':file}};
  const sources=documentCatalog([[{path:'a.pdf'},file]]),evidence=structuredClone(sources);
  let active=0,peak=0,joined='';
  const notifications=[];
  const result=await documentPayload({snapshot,instruction:'分析',configs:[{contextWindowTokens:16384}],
    payload:{sourceTexts:sources,evidence,question:'概括'},concurrency:3,
    progress:p=>notifications.push(p),
    delivered:part=>{assert.equal(part[0].startOffset,joined.length);joined+=part[0].excerpt;markDelivered(evidence,part);},
    summarize:async({documentBatch:batch,sourceTexts})=>{
      if(batch.index===2 && !batch.part)throw Object.assign(Error('window'),{code:'MODEL_CONTEXT_EXCEEDED'});
      active++;
      peak=Math.max(active,peak);
      await new Promise(resolve=>setTimeout(resolve,batch.index===1?25:3));
      active--;
      return String(sourceTexts[0].startOffset);
    }});
  assert.equal(peak,3);
  assert.equal(joined===content,true);
  assert.equal(evidence[0].textComplete,true);
  assert.ok(notifications.some(p=>p.remainingSeconds>0));
  assert.equal(notifications.at(-1).total,notifications.at(-1).completed);
  assert.equal(notifications.at(-1).total+1,result.batchCount);
  const offsets=result.documentSummaries.map(Number);
  assert.deepEqual(offsets,offsets.toSorted((a,b)=>a-b));
});

test('small-window follow-up reads original rows in parallel without losing the last row',async t=>{
  const root=await scratch(t),path=join(root,'bank.csv');
  const input=csv+('2025-02,0.03,A,CNY,private-example\n'.repeat(900))+'2025-03,-5,A,CNY,TAIL';
  await writeFile(path,input);
  let active=0,peak=0;
  const pieces=[],progress=[];
  const run=new AgentRun({mode:'rwkv',sourceMode:'files',selectedFiles:[path],question,
    context:{question:'上一轮按摘要查找记录'},config:{contextWindowTokens:8192,concurrency:2}},
    await scratch(t),e=>{if(e.type==='input.batch_progress')progress.push(e.payload);},
    {provider:{generate:async(_,p)=>{
      assert.equal(p.tableSummary,undefined);
      if(!p.documentBatch)return {answer:'复核完毕。'};
      active++;
      peak=Math.max(peak,active);
      pieces.push(...p.sourceTexts.map(s=>s.excerpt));
      await new Promise(resolve=>setTimeout(resolve,5));
      active--;
      return {answer:'本批完成。'};
    }}});
  const state=await run.execute();
  assert.equal(state.status,'completed',state.error);
  assert.equal(peak,2);
  assert.ok(pieces.join('')===input);
  assert.equal(progress.at(-1).completed,pieces.length);
  assert.ok(progress[1].remainingSeconds>0);
});

test('cancel stops new batch submissions and waits for both active requests before returning',async()=>{
  const ctl=new AbortController(),file={content:'x'.repeat(120000)};
  const sourceTexts=documentCatalog([[{path:'a.docx'},file]]);
  let started=0,finished=0;
  await assert.rejects(documentPayload({
    snapshot:{files:{'a.docx':file}},instruction:'总结',configs:[{contextWindowTokens:8192}],
    payload:{sourceTexts,evidence:sourceTexts,question:'总结'},concurrency:2,signal:ctl.signal,
    delivered:()=>assert.fail('cancelled task must not count as read'),
    summarize:async()=>{
      if(++started===2)ctl.abort();
      await new Promise(resolve=>setTimeout(resolve,started*5));
      finished++;
      ctl.signal.throwIfAborted();
    }
  }),{name:'AbortError'});
  assert.equal(started,2);
  assert.equal(finished,2);
});
