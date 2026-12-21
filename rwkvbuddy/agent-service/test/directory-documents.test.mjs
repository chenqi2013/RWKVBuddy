import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { AgentRun } from '../src/engine.mjs';
import { indexProject, projectTool, prepareDocuments, documentFacts, projectCoverage } from '../src/project-workspace.mjs';
import { xlsxFixture, docxFixture, pdfFixture } from './document-fixtures.mjs';

async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-doc-directory-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const workspace = join(root, '资料');
  await mkdir(join(workspace, 'F-3'), { recursive: true });
  return { root, workspace };
}

test('indexed document reads parse actual cells and deduplicate parallel reads with extraction provenance', async t => {
  const { workspace } = await fixture(t);
  await writeFile(join(workspace, 'F-3', '账表.xlsx'), xlsxFixture());
  const snapshot = await indexProject(workspace);
  assert.equal(snapshot.index['F-3/账表.xlsx'].readable, true);
  const evidence = [];
  const reads = await Promise.all(Array.from({ length: 3 }, () =>
    projectTool('read_file', { path: 'F-3/账表.xlsx', lineCount: 200 }, snapshot, evidence)));
  assert.ok(reads.every(read => /B1=1200.5/.test(read.text)));
  assert.match(reads[0].text, /C2=.*1000.5/);
  assert.equal(evidence.length, 1);
  assert.equal(evidence[0].extracted, true);
  assert.equal(Object.keys(snapshot.files).length, 1);
  assert.equal(snapshot.inputHashes['F-3/账表.xlsx'], snapshot.files['F-3/账表.xlsx'].hash);
});

test('assigned @全体 shares real directory documents with every expert and discloses exclusions and duplicates', async t => {
  const { root, workspace } = await fixture(t);
  await writeFile(join(workspace, 'F-3', '账表.xlsx'), xlsxFixture());
  await writeFile(join(workspace, '副本.xlsx'), xlsxFixture());
  await writeFile(join(workspace, '说明.docx'), docxFixture());
  await writeFile(join(workspace, '报告.pdf'), pdfFixture());
  await writeFile(join(workspace, '发票.png'), Buffer.from([0x89, 0x50, 0x4e, 0x47]));
  await writeFile(join(workspace, '流水.xls'), 'legacy');
  const seen = [];
  const events = [];
  const provider = { generate: async (instruction, payload) => {
    if (payload.members) {
      assert.ok(payload.files.some(file => file.path === 'F-3/账表.xlsx' && file.readable));
      assert.ok(payload.files.some(file => file.path === '发票.png' && file.readable === false && file.reason));
      assert.equal(payload.project.coverage.parsed, 4);
      // Deliberately omit two experts: @全体 must still call them.
      return { assignments: [{ roleId: 'risk', task: '核对风险证据' }] };
    }
    seen.push(payload.member.id);
    assert.equal(payload.sourceTexts.length, 3);
    assert.deepEqual(new Set(payload.project.coverage.duplicates[0]),new Set(['副本.xlsx','F-3/账表.xlsx']));
    const sheets=payload.sourceTexts.filter(file=>file.workbook);
    assert.equal(sheets.length,1);
    assert.match(sheets[0].excerpt, /B1=1200.5/);
    assert.match(instruction, /备注中的“异常”只是线索/);
    assert.match(instruction, /最终 answer 必须包含至少一张 Markdown 数据表/);
    assert.doesNotMatch(instruction, /这是本地项目探索任务/);
    assert.equal(payload.project.coverage.excluded.length, 2);
    assert.equal(payload.project.coverage.duplicates.length, 1);
    return { answer: '已核对提供的正文；图片和 XLS 未分析。[E1]' };
  } };
  const state = await new AgentRun({ question: '看看这些文件里是否存在什么风险 @全体', mode: 'rwkv', workspace,
    team: { name: '财务分析团队', speakingMode: 'assigned', members: [
      { id: 'finance', name: '财务分析师', prompt: '核对收入成本和现金流' },
      { id: 'data', name: '数据分析师', prompt: '核算差异' },
      { id: 'risk', name: '风险评估师', prompt: '核对风险证据' },
    ] } }, join(root, 'runs'), event => events.push(event), { provider }).execute();
  assert.deepEqual(new Set(seen), new Set(['finance', 'data', 'risk', 'host']));
  assert.equal(Object.keys(state.tasks).length, 3);
  assert.equal(state.status, 'completed', state.error);
  assert.equal(state.coverage.partial, true);
  assert.ok(state.messages.every(message => message.status === 'completed'));
  assert.equal(state.coverage.total, 6);
  assert.equal(state.coverage.provided, 3);
  assert.equal(state.coverage.reused.length,1);
  assert.equal(state.coverage.covered,4);
  assert.deepEqual(state.coverage.unread, []);
  assert.equal(state.coverage.excluded.length, 2);
  assert.deepEqual(state.coverage.byExtension['.png'], { total: 1, excluded: 1 });
  assert.deepEqual(state.coverage.byExtension['.xls'], { total: 1, excluded: 1 });
  assert.deepEqual(state.coverage.byExtension['.xlsx'], { total: 2, excluded: 0 });
  assert.match(state.report, /旧版 XLS/);
  assert.match(state.report, /不能重复加总/);
  assert.ok(events.some(event => event.type === 'input.coverage'));
  const saved = JSON.parse(await readFile(join(root, 'runs', state.id, 'inputs.snapshot.json'), 'utf8'));
  assert.match(saved.files['F-3/账表.xlsx'].content, /销售明细/);
});

test('preparation and initial context limits leave unread and truncated documents visible', async t => {
  const { workspace } = await fixture(t);
  for (let i = 0; i < 22; i++) await writeFile(join(workspace, `${String(i).padStart(2, '0')}.txt`), `资料编号 ${i}\n` + '金额 123\n'.repeat(2500));
  const snapshot = await indexProject(workspace);
  await prepareDocuments(snapshot);
  const facts = documentFacts(snapshot);
  const coverage = projectCoverage(snapshot);
  assert.equal(coverage.parsed, 20);
  assert.equal(coverage.unread.length, 22 - facts.files.length);
  assert.ok(coverage.unread.length > 0);
  assert.equal(coverage.incomplete.length, facts.files.length);
  assert.equal(coverage.partial, true);
  assert.ok(facts.files.reduce((sum, file) => sum + file.excerpt.length + 1, 0) <= 60000);
  assert.ok(facts.evidence.every(source => source.end < snapshot.files[source.path].lines));
});

test('unsupported-only and corrupt document directories cannot produce completed analyses', async t => {
  const { root, workspace } = await fixture(t);
  await writeFile(join(workspace, '发票.png'), 'image');
  await writeFile(join(workspace, '损坏.xlsx'), 'invalid zip');
  let called = false;
  const state = await new AgentRun({ question: '分析风险', mode: 'rwkv', workspace }, join(root, 'runs'), () => {},
    { provider: { generate: async () => { called = true; return { answer: '已完成' }; } } }).execute();
  assert.equal(called, false);
  assert.equal(state.status, 'failed');
  assert.equal(state.coverage.excluded.length, 2);
  assert.match(state.error, /没有可读取的正文/);
});

test('source-team roles each need their own real read even when a peer has already cited evidence', async t => {
  const { root, workspace } = await fixture(t);
  await writeFile(join(workspace, 'main.js'), 'export const revenue = 1200;');
  const provider = { generate: async (_instruction, payload) => {
    if (payload.member.id === 'first' && !payload.toolResults.length)
      return { tool: 'read_file', arguments: { path: 'main.js' } };
    if (payload.member.id === 'second') return { answer: '假装已读取。' };
    if (payload.member.id === 'host' && !payload.toolResults.length)
      return { tool: 'read_file', arguments: { path: 'main.js' } };
    return { answer: '已核对当前正文。[E1]' };
  } };
  const state = await new AgentRun({ question: '分析', mode: 'rwkv', workspace,
    team: { name: '检查', speakingMode: 'sequential', members: [
      { id: 'first', name: '甲', prompt: '读取分析' }, { id: 'second', name: '乙', prompt: '读取核对' },
    ] } }, join(root, 'runs'), () => {}, { provider }).execute();
  assert.equal(state.messages.find(message => message.roleId === 'second').status, 'failed');
  assert.equal(state.status, 'partial');
});
