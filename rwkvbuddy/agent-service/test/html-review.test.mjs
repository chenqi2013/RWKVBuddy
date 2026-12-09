import test from 'node:test';
import assert from 'node:assert/strict';
import {htmlReviewDocument, correctHtmlText} from '../src/html-review.mjs';
const html='<!DOCTYPE html><html><head><title>报告</title><style>.card{color:red}</style></head><body><section class="card"><p>成本控制改善</p></section><script>const x=1;</script></body></html>';
test('review exposes text node IDs, excluding styles, scripts and attributes',()=>{
 const page=htmlReviewDocument(html);assert.deepEqual(page.text.map(n=>n.text),['报告','成本控制改善']);
});

test('review keeps table row and cell boundaries with references to visible text',()=>{
 const page=htmlReviewDocument('<html><head></head><body><table><tr><th>分类</th><th>客户</th><th>营收</th></tr><tr><td>非新客</td><td><b>上海</b>智联科技</td><td>140,000</td></tr></table></body></html>');
 const text=new Map(page.text.map(n=>[n.id,n.text]));
 assert.equal(page.tables.length,1);
 assert.deepEqual(page.tables[0].rows.map(row=>row.map(cell=>cell.textIds.map(id=>text.get(id)).join(''))),[['分类','客户','营收'],['非新客','上海智联科技','140,000']]);
 assert.ok(page.tables[0].rows[0].every(cell=>cell.header));
 assert.ok(page.tables[0].rows[1].every(cell=>!cell.header));
});
test('correction only substitutes quoted source text, preserving page design and escaping content',()=>{
 const page=htmlReviewDocument(html),id=page.text.find(n=>n.text==='成本控制改善').id;
 const result=correctHtmlText(page,{edits:[{id,text:'成本70000元'}],notes:['仅覆盖两期。']},'成本70000元。仅覆盖两期。');
 assert.match(result,/class="card"/);assert.match(result,/\.card\{color:red\}/);assert.match(result,/const x=1/);assert.ok(!result.includes('成本控制改善'));assert.match(result,/仅覆盖两期。/);
 const escaped=correctHtmlText(htmlReviewDocument(html),{edits:[{id,text:'<b>原文</b>'}]},'<b>原文</b>');assert.match(escaped,/&lt;b&gt;原文&lt;\/b&gt;/);
});
test('rejects invented facts, invalid IDs and notes outside the source',()=>{
 const page=htmlReviewDocument(html);
 assert.throws(()=>correctHtmlText(page,{edits:[{id:'t1',text:'利润增加50%'}]},'成本70000元'),/超出/);
 assert.throws(()=>correctHtmlText(page,{edits:[{id:'missing',text:''}]},'成本70000元'),/超出/);
 assert.throws(()=>correctHtmlText(page,{notes:['预测明年利润翻倍']},'成本70000元'),/超出/);
});
test('applies a grounded classification fix without applying unrelated synthesized numbers or wording',()=>{
 const page=htmlReviewDocument('<!DOCTYPE html><html><head><title>报告</title></head><body><table><tr><td>新客</td><td>上海智联科技</td><td>140,000</td></tr></table></body></html>');
 const id=page.text.find(n=>n.text==='新客').id,amount=page.text.find(n=>n.text==='140,000').id;
 const result=correctHtmlText(page,{edits:[{id,text:'新客/非核心客户'},{id:amount,text:'营收140,000'}],notes:['利润增加50%']},'新客/非核心客户：上海智联科技140,000（非新客）。');
 assert.match(result,/新客\/非核心客户/);
 assert.ok(!result.includes('营收140,000'));
 assert.ok(!result.includes('利润增加50%'));
 assert.match(result,/<td>140,000<\/td>/);
});

test('does not append the same source note again when it is already visible',()=>{
 const page=htmlReviewDocument(html),id=page.text.find(n=>n.text==='成本控制改善').id;
 const source='成本70000元。仅覆盖两期。';
 const once=correctHtmlText(page,{edits:[{id,text:'成本70000元'}],notes:['仅覆盖两期。','仅覆盖两期。']},source);
 assert.equal(once.split('仅覆盖两期。').length-1,1);
 assert.throws(()=>correctHtmlText(htmlReviewDocument(once),{notes:['仅覆盖两期。']},source),/没有可安全应用/);
});
