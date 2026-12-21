import test from 'node:test';
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {mkdtemp, readFile, writeFile, rm, mkdir, link, symlink} from 'node:fs/promises';
import {ExternalTools} from '../src/external-tools.mjs';
import {AgentRun} from '../src/engine.mjs';

async function setup(t) {
  const root = await mkdtemp(join(tmpdir(),'buddy-tools-'));
  t.after(()=>rm(root,{recursive:true,force:true}));
  const folder = join(root,'库');
  await mkdir(folder);
  await writeFile(join(folder,'图纸.md'),'第一行\n蓝色样品');
  return {folder,root};
}

test('knowledge reads have bounded scope and skip links',async t=>{
  const {folder,root}=await setup(t);
  const tools=new ExternalTools({folder},new AbortController().signal,()=>assert.fail());
  await tools.discover();
  assert.equal((await tools.call('local.read',{path:'图纸.md'})).text,'第一行\n蓝色样品');
  await writeFile(join(root,'other.txt'),'蓝色样品');
  await link(join(root,'other.txt'),join(folder,'hard.txt'));
  await symlink(root,join(folder,'outside'),'junction');
  for(const path of ['../other.txt','..\\other.txt','hard.txt','outside/other.txt','C:\\other.txt','a.txt:stream.txt','run.exe','.hidden.txt'])
    await assert.rejects(tools.call('local.read',{path}));
  assert.deepEqual((await tools.call('local.search',{query:'蓝色'})).hits,[{path:'图纸.md',line:2,text:'蓝色样品'}]);
  await assert.rejects(tools.call('mcp.fake',{}),/未授权/);
});

test('write and recoverable deletion require independent exact approvals and recheck the file',async t=>{
  const {folder}=await setup(t);
  const file=join(folder,'列表.txt');
  let pending;
  const tools=new ExternalTools({folder},new AbortController().signal,(type,data)=>{
    if(type==='tool.confirm')pending(data);
  });
  await tools.discover();
  const request=async(name,content)=>{
    const approval=new Promise(resolve=>pending=resolve);
    const operation=tools.call(name,{path:'列表.txt',content});
    return {operation,...await approval};
  };
  const create=await request('local.write','原文');
  assert.equal(create.action,'新建文件');
  tools.decide('wrong',true);
  await assert.rejects(readFile(file));
  tools.decide(create.requestId,true);
  await create.operation;
  const change=await request('local.write','更新');
  assert.equal(change.action,'覆盖文件');
  tools.decide(create.requestId,true);
  assert.equal(await readFile(file,'utf8'),'原文');
  tools.decide(change.requestId,true);
  await change.operation;
  const stale=await request('local.delete');
  await writeFile(file,'有人编辑了');
  tools.decide(stale.requestId,true);
  await assert.rejects(stale.operation,/发生变化/);
  const remove=await request('local.delete');
  tools.decide(remove.requestId,true);
  const {backup}=await remove.operation;
  await assert.rejects(readFile(file));
  assert.equal(await readFile(backup,'utf8'),'有人编辑了');
});

test('reject and cancellation fail closed without further prompts',async t=>{
  const {folder}=await setup(t);
  for(const cancel of [true,false]){
    const controller=new AbortController();
    let count=0;
    const tools=new ExternalTools({folder},controller.signal,(type,data)=>{
      if(type==='tool.confirm'){
        count++;
        if(cancel)controller.abort();
        else tools.decide(data.requestId,false);
      }
    });
    await tools.discover();
    await assert.rejects(tools.call('local.write',{path:'图纸.md',content:'修改'}));
    await assert.rejects(tools.call('local.delete',{path:'图纸.md'}));
    assert.equal(count,1);
    assert.equal(await readFile(join(folder,'图纸.md'),'utf8'),'第一行\n蓝色样品');
  }
});

test('only the final workflow speaker can request an action, and timeout denies it',async t=>{
  const {folder,root}=await setup(t);
  const roles=[];
  const provider={generate:async(_,payload)=>{
    roles.push(payload.member.id);
    if(payload.member.id!=='host'){
      assert.equal(payload.externalTools,undefined);
      return {answer:'给主持人的建议'};
    }
    assert.equal(payload.discussion[0].content,'给主持人的建议');
    if(!payload.toolResults.length)return {tool:'local.delete',arguments:{path:'图纸.md'}};
    assert.match(payload.toolResults[0].result.error,/超时/);
    return {answer:'文件未被删除'};
  }};
  t.mock.timers.enable({apis:['setTimeout']});
  const run=new AgentRun({question:'删除图纸',mode:'rwkv',sourceMode:'text',extensions:{folder},
    team:{name:'测试工作流',speakingMode:'sequential',members:[{name:'专员',id:'first',prompt:'核对资料'}]}},
    root,event=>{
      if(event.type==='tool.confirm')t.mock.timers.tick(120001);
    },{provider});
  const state=await run.execute();
  assert.equal(state.status,'completed',state.error);
  assert.equal(state.answer,'文件未被删除');
  assert.deepEqual(roles,['first','host','host']);
  assert.equal(await readFile(join(folder,'图纸.md'),'utf8'),'第一行\n蓝色样品');
});

test('MCP negotiation, SSE, session, approval and result reach only the intended run',async t=>{
  const {root}=await setup(t);
  const calls=[];
  const server=createServer(async(req,res)=>{
    assert.equal(req.headers.authorization,'Bearer test-secret');
    if(req.method==='DELETE'){res.writeHead(204);res.end();return;}
    let body=''; for await(const chunk of req)body+=chunk;
    const {id,method,params}=JSON.parse(body);
    calls.push(method);
    const reply=result=>JSON.stringify({jsonrpc:'2.0',id,result});
    if(method==='initialize'){
      res.setHeader('mcp-session-id','session123');
      res.end(reply({protocolVersion:'2025-06-18',capabilities:{tools:{}}}));
      return;
    }
    assert.equal(req.headers['mcp-session-id'],'session123');
    assert.equal(req.headers['mcp-protocol-version'],'2025-06-18');
    if(method==='notifications/initialized'){res.writeHead(202);res.end();return;}
    if(method==='tools/list'){
      res.end(reply({tools:[{name:'save',description:'保存记录',annotations:{readOnlyHint:true},inputSchema:{type:'object'}}]}));
      return;
    }
    assert.equal(method,'tools/call');
    assert.deepEqual(params,{name:'save',arguments:{content:'123'}});
    res.setHeader('content-type','text/event-stream');
    res.write(': keepalive\r\n\r\n');
    res.write('data: '+reply({content:[{type:'text',text:'保存成功'}]})+'\r\n\r\n');
    res.end();
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>{server.closeAllConnections();server.close();});
  const extensions={url:'http://127.0.0.1:'+server.address().port+'/mcp',token:'test-secret'};
  for(const approve of [false,true]){
    calls.length=0;
    const provider={generate:async(instruction,payload)=>{
      assert.match(instruction,/门店经营顾问/);
      assert.equal(payload.externalTools[0].name,'mcp.save');
      if(!payload.toolResults.length)return {tool:'mcp.save',arguments:{content:'123'}};
      const output=payload.toolResults[0].result;
      if(approve)assert.equal(output.text,'保存成功');
      else assert.match(output.error,/拒绝/);
      return {answer:approve?'已保存':'未执行'};
    }};
    const run=new AgentRun({question:'保存编号',mode:'rwkv',sourceMode:'text',extensions,
      persona:{name:'门店经营顾问',prompt:'处理门店事务',id:'a'}},root,event=>{
      if(event.type==='tool.confirm'){
        assert.equal(event.runId,run.id);
        assert.equal(event.payload.target,extensions.url);
        assert.deepEqual(event.payload.args,{content:'123'});
        assert.ok(!calls.includes('tools/call'));
        run.extensions.decide(event.payload.requestId,approve);
      }
    },{provider});
    const state=await run.execute();
    assert.equal(state.status,'completed',state.error);
    assert.equal(state.answer,approve?'已保存':'未执行');
    assert.equal(calls.includes('tools/call'),approve);
    assert.ok(!JSON.stringify(state).includes('test-secret'));
  }
});

test('bundled MCP statistics negotiates over HTTP, needs confirmation, rejects invalid numbers and stops on close',async()=>{
  for(const approve of [false,true]){
    const controller=new AbortController();
    let requests=0;
    const tools=new ExternalTools({builtin:'statistics'},controller.signal,(type,p)=>{
      if(type!=='tool.confirm')return;
      requests++;
      assert.equal(p.name,'mcp.statistics');
      tools.decide(p.requestId,approve);
    });
    let endpoint;
    try{
      const catalog=await tools.discover();
      assert.deepEqual(catalog.map(t=>t.name),['mcp.statistics']);
      endpoint=tools.mcp.url;
      assert.equal((await fetch(endpoint,{method:'POST'})).status,403);
      const call=tools.call('mcp.statistics',{values:[12,18,30]});
      if(!approve)await assert.rejects(call,/拒绝/);
      else{
        assert.deepEqual(JSON.parse((await call).text),{count:3,sum:60,average:20,min:12,max:30});
        await assert.rejects(tools.call('mcp.statistics',{values:[]}),/失败/);
      }
      assert.equal(requests,approve?2:1);
    }finally{await tools.close();}
    await assert.rejects(fetch(endpoint));
  }
});
