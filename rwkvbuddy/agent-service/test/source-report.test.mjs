import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { prepareSourceReport, bindSourceReport, verifySourceReport } from '../src/source-report.mjs';
import { htmlReviewDocument } from '../src/html-review.mjs';
import { readReportLayout } from '../src/report-layout.mjs';

const answer = `结论：整体销售额下降，华东占约40%。

## 整体月度数据（单位：元）

| 月份 | 销售额 | 毛利 | 毛利率 |
|---|---:|---:|---|
| 2026-08 | 3,700,000 | 1,110,000 | 30.0% |
| 2026-11 | 2,780,000 | 约0.82–0.83M | 约29.5%以下 |

说明：估算或待核实，不应作为最终财务结论。

## 变化趋势
- 华东：8月约1.62M，11月约0.78M。

## 异常与风险
- 新客/非核心客户：上海智联科技140,000（非新客）。新客合计290,000。

## 建议
- 补齐核算；仅覆盖当前文件。
`;

test('source binding retains each table cell, source scope and limitation in order', () => {
  const report = prepareSourceReport(answer);
  const page = bindSourceReport(report, '<html><head><meta name="report-palette" content="emerald"><meta name="report-spacing" content="compact"></head><body>华东总营收3,700,000</body></html>');
  const doc = htmlReviewDocument(page), text = new Map(doc.text.map(n => [n.id, n.text]));
  assert.deepEqual(doc.tables[0].rows.map(row => row.map(cell => cell.textIds.map(id => text.get(id)).join(''))), [
    ['月份','销售额','毛利','毛利率'], ['2026-08','3,700,000','1,110,000','30.0%'], ['2026-11','2,780,000','约0.82–0.83M','约29.5%以下'],
  ]);
  for (const statement of ['不应作为最终财务结论','华东：8月约1.62M，11月约0.78M。','新客/非核心客户：上海智联科技140,000（非新客）。新客合计290,000。','仅覆盖当前文件']) assert.ok(page.includes(statement));
  assert.ok(page.indexOf('变化趋势') < page.indexOf('异常与风险'));
  assert.ok(!page.includes('华东总营收'));
  assert.match(page,/#17624b/);
  assert.deepEqual(verifySourceReport(page, answer), { valid: true, method: 'source-binding', sourceHash: createHash('sha256').update(answer).digest('hex') });
});

test('arbitrary model body, CSS, scripts and invented headings cannot cross the design boundary', () => {
  const malicious='<html><head><meta name="report-palette" content="white"><style>article{display:none}td:after{content:"999999"}</style><script>fetch("https://example.com")</script></head><body><h1>成本控制改善</h1><iframe></iframe></body></html>';
  const html=bindSourceReport(answer, malicious);
  for(const forbidden of ['article{display:none}','999999','<script','<iframe','成本控制改善','example.com']) assert.ok(!html.includes(forbidden));
  assert.equal(verifySourceReport(html, answer).valid,true);
});

test('deterministic validation rejects changed numbers, omitted paragraphs, injected content or hidden data', () => {
  const html=bindSourceReport(answer);
  for(const modified of [
    html.replace('>2,780,000<','>780,000<'),
    html.replace('不应作为最终财务结论','可直接作为最终结论'),
    html.replace(/<p>说明：[\s\S]*?<\/p>/,''),
    html.replace('</article>','<p>利润翻倍</p></article>'),
    html.replace('</style>','article{display:none}</style>'),
    html.replace('</body>','<script>document.body.remove()</script></body>'),
  ]) { assert.notEqual(modified,html);assert.throws(()=>verifySourceReport(modified,answer),/一致性校验失败/); }
  assert.throws(()=>verifySourceReport(html, answer+'新增数据'),/一致性校验失败/);
});

test('report markup is displayed as data, never as executable HTML', () => {
  const source='## 说明\n<script>alert(1)</script>\n\n[原始链接](javascript:alert(1))\n\n`金额 < 30`';
  const html=bindSourceReport(source);
  assert.ok(!html.includes('<script>'));assert.ok(!html.includes('href="javascript:'));
  assert.ok(html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'));
  assert.ok(html.includes('金额 &lt; 30'));
  assert.equal(verifySourceReport(html, source).valid,true);
});

test('creative model grid and gradients survive while every atomic source section stays unchanged', () => {
  const report=prepareSourceReport(answer);
  const slots=report.blocks.map((b,i)=>`<section data-report-slot="${b.id}" data-surface="${i?'accent':'hero'}" style="background:linear-gradient(120deg, #312e81, #0f172a);padding:18px;border-radius:24px"></section>`).join('');
  const design=`<html><head><meta name="report-palette" content="indigo"></head><body><main data-report-columns="3" style="gap:28px;background:#eef2ff"><h1>虚构总营收999999</h1>${slots}</main></body></html>`;
  const page=bindSourceReport(report,design);
  assert.ok(page.includes('data-columns="3"'));
  assert.ok(page.includes('linear-gradient(120deg, #312e81, #0f172a)'));
  assert.ok(page.includes('gap:28px'));
  assert.ok(!page.includes('虚构总营收999999'));
  for(const block of report.blocks) assert.ok(page.includes(block.html));
  assert.equal(bindSourceReport(report,page),page,'binding a streamed page again must retain its design');
  assert.equal(verifySourceReport(page,report).valid,true);
});

test('missing, duplicated or reordered layout slots preserve the complete source order via fallback',()=>{
  const report=prepareSourceReport(answer);
  for(const ids of [report.blocks.slice(1).map(b=>b.id),report.blocks.map(b=>b.id).reverse(),[...report.blocks.map(b=>b.id),'s0']]) {
    const design=`<html><head></head><body><main data-report-columns="3">${ids.map(id=>`<section data-report-slot="${id}"></section>`).join('')}</main></body></html>`;
    const plan=readReportLayout(report,design);
    assert.equal(plan.columns,2);
    assert.deepEqual(plan.children.map(n=>n.id),report.blocks.map(b=>b.id));
    assert.equal(verifySourceReport(bindSourceReport(report,design),report).valid,true);
  }
});

test('model styling cannot hide, visually reorder, crop, overlay or squeeze content',()=>{
  const report=prepareSourceReport(answer);
  const unsafe='display:none;position:absolute;opacity:0;font-size:0;order:-1;overflow:hidden;height:0;max-height:1px;clip-path:inset(100%);transform:scale(0);background:url(https://example.com);padding:9999px;margin:-99px';
  const slots=report.blocks.map(b=>`<section data-report-slot="${b.id}" style="${unsafe}"></section>`).join('');
  const plan=readReportLayout(report,`<html><head></head><body><main style="${unsafe}">${slots}</main></body></html>`);
  const styles=[];const visit=n=>{styles.push(n.style);(n.children||[]).forEach(visit);};visit(plan);
  for(const style of styles) {assert.ok(!/display|position|opacity|font-size|order|overflow|height|clip|transform|url|9999|-99/.test(style));}
  assert.ok(styles.every(s=>!s.includes('padding')||s.includes('padding:24px')));
});

test('long reports bound design context while retaining every remaining section and last-row data',()=>{
  const source=Array.from({length:90},(_,i)=>`## 章节${i}\n\n原始记录${i}：金额${10000+i}，待核实。`).join('\n\n');
  const report=prepareSourceReport(source),html=bindSourceReport(report);
  assert.equal(report.blocks.length,48);
  for(let i=0;i<90;i++)assert.ok(html.includes(`原始记录${i}：金额${10000+i}，待核实。`));
  assert.equal(verifySourceReport(html,report).valid,true);
});
