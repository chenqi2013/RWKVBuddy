import test from 'node:test';
import assert from 'node:assert/strict';
import {webpageIntent} from '../src/webpage-intent.mjs';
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
