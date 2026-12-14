import test from 'node:test';
import assert from 'node:assert/strict';
import {conversationContext, conversationMessages} from '../src/conversation.mjs';
import {reusePageAnswer} from '../src/webpage-intent.mjs';
import {estimateTokens} from '../src/source-context.mjs';

function turn(id, parentRunId, answer) {
  return {id, parentRunId, question: '问题' + id, answer, sourceMode:'text', status:'completed', conversationId:'root'};
}

test('history follows only the selected branch and omits failures and unrelated conversations', () => {
  const runs = {
    other:{...turn('other',null,'不应跨对话'),conversationId:'other'},
    root:turn('root','other','初始约定'),
    failed:{...turn('failed','root',''),status:'failed',report:'服务连接失败'},
    sibling:turn('sibling','root','其他分支'),
    last:turn('last','failed','本轮修正'),
  };
  const context=conversationContext(runs.last,id=>runs[id],{question:'继续'});
  assert.deepEqual(conversationMessages(context).map(m=>m.content),['问题root','初始约定','问题last','本轮修正']);
});

test('long responses preserve the ending, with full history when the configured window fits', () => {
  const first=turn('root',null,'最早的约定');
  const last=turn('last','root','开头'+'正文'.repeat(10000)+'最终选择蓝色');
  const load=()=>first;
  const short=conversationContext(last,load,{question:'最终选了什么？',config:{contextWindowTokens:16384}});
  assert.equal(short.turns[0].answer,first.answer);
  assert.match(short.turns[1].answer,/^开头.*节选省略.*最终选择蓝色$/);
  assert.ok(estimateTokens(short)<6000);
  const full=conversationContext(last,load,{question:'继续',config:{contextWindowTokens:65536}});
  assert.equal(full.turns[1].answer,last.answer);
  assert.equal(JSON.stringify(full).split('最终选择蓝色').length,2);
});

test('a short conversation keeps turns older than the former twelve turn cutoff',()=>{
  const runs=Array.from({length:15},(_,i)=>turn(String(i),i?String(i-1):null,'回复'+i));
  const context=conversationContext(runs.at(-1),id=>runs[id],{question:'第一轮说了什么'});
  assert.equal(context.turns.length,15);
  assert.equal(context.turns[0].answer,'回复0');
});

test('a small text-only connection still receives its previous short answer',()=>{
  const previous=turn('root',null,'项目代号为紫杉');
  const context=conversationContext(previous,()=>null,{question:'代号是什么',config:{contextWindowTokens:8192,maxTokens:4096}});
  assert.equal(context.turns[0].answer,previous.answer);
});

test('format reuse is narrowly scoped to a previous answer or page',()=>{
  const parent=turn('root',null,'分析结果');
  assert.equal(reusePageAnswer('再生成一次',parent),false);
  assert.equal(reusePageAnswer('把上面的分析结果做成网页',parent),true);
  parent.htmlGeneration={status:'completed'};
  assert.equal(reusePageAnswer('请再生成一次。',parent),true);
  for(const q of ['继续解释','不要生成网页','再生成一次销售分析，改为华南','把上面结果做成Word','网页怎么做？'])
    assert.equal(reusePageAnswer(q,parent),false,q);
});
