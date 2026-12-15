import test from 'node:test';
import assert from 'node:assert/strict';
import {webpageIntent,pageSourceAnswer,pageSubject} from '../src/webpage-intent.mjs';
test('an explanation of a prompt is not an instruction to produce its example dashboard',()=>{
 const q='这个是什么的内容，最后给生成一个网页';
 assert.equal(webpageIntent(q).generate,true);
 assert.equal(webpageIntent('这个提示词讲了什么，并生成网页').generate,true);
 assert.equal(pageSubject(q,'提示词要求分析营收、成本、毛利。'),'document');
 assert.equal(pageSubject('生成网页','该文件是一份高管经营决策场景的 AI 提示词模板，用于分析营收。'),'document');
 assert.equal(pageSubject('生成网页','旅行计划，预算2026年再商议。'),'general');
 assert.equal(pageSubject('生成网页','本月营收为100万元。'),'business');
});
test('strip only a trailing full page after an answer, preserving requested code and fragments',()=>{
 const html='<!DOCTYPE html><html><body>演示</body></html>';
 const sample='简介\n\n---\n\n以下为您生成的网页：\n\n```html\n'+html+'\n```';
 assert.equal(pageSourceAnswer('生成网页',sample),'简介');
 assert.equal(pageSourceAnswer('生成网页','简介\n\n'+html),'简介');
 assert.equal(pageSourceAnswer('生成网页','简介\n\n---\n\n下面为你生成一个网页，直观展示该提示词模板的结构与用法。'),'简介');
 assert.equal(pageSourceAnswer('提供完整HTML代码',sample),sample);
 for(const answer of [html,'解释\n\n```html\n<p>示例</p>\n```',sample+'\n后文']){
   assert.equal(pageSourceAnswer('生成网页',answer),answer);
 }
});
test('ordinary questions, web discussions and opt-outs never trigger automatic pages',()=>{
 for(const q of ['你好','RWKV是什么','网页生成的prompt是什么','请发我生成网页的prompt','如何生成一个网页？','How do I create a webpage?','你支持生成网页吗？','生成网页需要多久？','不要生成网页，只分析数据','只要文字回答本月经营情况','生成Word报告'])
  assert.equal(webpageIntent(q,true).generate,false,q);
});
test('explicit webpage requests work even when model omits the decision',()=>{
 for(const q of ['整理数据并生成网页','把刚才结果做成网页','生成一个网页展示分析结果','请生成网页，参数由你决定','能帮我生成网页吗？','分析销售数据并生成可视化看板'])
  assert.equal(webpageIntent(q).generate,true,q);
});
test('ambiguous report requests use a strict boolean recommendation and never guess from content alone',()=>{
 const q='根据这些资料整理经营趋势和风险建议';
 assert.equal(webpageIntent(q).generate,false);assert.equal(webpageIntent(q,'true').generate,false);
 assert.equal(webpageIntent(q,true,'适合综合报告展示').generate,true);
 assert.equal(webpageIntent(q,false).generate,false);
});
