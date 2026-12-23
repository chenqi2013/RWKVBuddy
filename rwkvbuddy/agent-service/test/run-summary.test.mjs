import test from 'node:test';
import assert from 'node:assert/strict';
import { teamGenerationComplete, savedGenerationStatus } from '../src/run-status.mjs';
import { contentCoverage } from '../src/content-coverage.mjs';

const complete = { status: 'partial', team: { name: '团队' }, answer: '汇总',
  messages: [{ roleId: 'expert', status: 'completed' }, { roleId: 'host', status: 'completed', final: true }] };

test('successful roles plus final reply complete a team despite coverage warnings', () => {
  assert.equal(teamGenerationComplete({ ...complete, coverage: { partial: true } }), true);
  assert.equal(savedGenerationStatus(complete), 'completed');
  assert.equal(savedGenerationStatus({ ...complete, error: '成果文件写入失败' }), 'partial');
  for (const status of ['failed', 'cancelled', 'running']) {
    assert.equal(savedGenerationStatus({ ...complete, messages: [
      { roleId: 'expert', status }, complete.messages[1],
    ] }), 'partial');
  }
  assert.equal(savedGenerationStatus({ ...complete, messages: [complete.messages[0]] }), 'partial');
  assert.equal(savedGenerationStatus({ ...complete, messages: [] }), 'partial');
  assert.equal(savedGenerationStatus({ ...complete, team: null }), 'partial');
  for (const status of ['cancelled', 'failed', 'interrupted', 'running']) {
    assert.equal(savedGenerationStatus({ ...complete, status }), status);
  }
  assert.equal(teamGenerationComplete({ ...complete, messages: [
    { roleId: 'expert', status: 'completed', final: true },
  ] }), true, 'a directly mentioned expert can be the final speaker');
});

test('identical files use a supplied full copy; unsupported files remain disclosed', () => {
  const old = { total: 5, parsed: 4, provided: 2, unread: ['copy.png', 'untouched.txt'],
    incomplete: ['excerpt.png'], excluded: [{ path: 'legacy.xls', reason: '旧版 XLS 暂不支持' }],
    duplicates: [['original.png', 'copy.png', 'excerpt.png']], partial: true };
  const coverage = contentCoverage(old);
  assert.deepEqual(coverage.unread, ['untouched.txt']);
  assert.deepEqual(coverage.incomplete, []);
  assert.deepEqual(coverage.reused, [{ path: 'copy.png', sourcePath: 'original.png', partial: false }]);
  assert.equal(coverage.covered, 3);
  assert.equal(coverage.excluded.length, 1);
  assert.equal(coverage.partial, true);
  assert.deepEqual(old.unread, ['copy.png', 'untouched.txt'], 'saved metadata is not mutated');
  assert.equal(contentCoverage(coverage), coverage, 'new-format coverage is not counted twice');
});

test('partial text cannot be upgraded to full by a duplicate, or by OCR alone', () => {
  const initial = { provided: 1, unread: ['copy.png'], incomplete: ['original.png'], excluded: [],
    duplicates: [['original.png', 'copy.png']] };
  const partial = contentCoverage(initial);
  assert.deepEqual(partial.incomplete, ['original.png', 'copy.png']);
  assert.equal(partial.reused[0].partial, true);
  assert.equal(partial.partial, true);
  const unsupplied = contentCoverage({ ...initial, provided: 0,
    unread: ['original.png', 'copy.png'], incomplete: [] });
  assert.equal(unsupplied.covered, 0);
  assert.deepEqual(unsupplied.reused, []);
  assert.equal(unsupplied.unread.length, 2);
});

test('only input coverage changes a historical single answer from partial to completed',()=>{
  const run={status:'partial',answer:'已有明确结论',coverage:{partial:true,excluded:[{path:'旧表.xls'}]}};
  assert.equal(savedGenerationStatus(run),'completed');
  assert.equal(savedGenerationStatus({...run,coverage:null,attachments:[{status:'rejected'}]}),'completed');
  for(const extra of [{answer:''},{coverage:null},{error:'交付失败'},{failedFiles:[{name:'报告'}]},
      {htmlGeneration:{status:'failed'}},{htmlGeneration:{status:'partial'}},{media:{type:'image'}}])
    assert.equal(savedGenerationStatus({...run,...extra}),'partial');
  assert.equal(run.status,'partial');
});
