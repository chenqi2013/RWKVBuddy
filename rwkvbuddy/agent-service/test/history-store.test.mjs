import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, rmSync, utimesSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { HistoryStore } from '../src/history-store.mjs';

const first = '11111111-1111-4111-8111-111111111111';
const second = '22222222-2222-4222-8222-222222222222';
function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'buddy-history-index-'));
  t.after(() => {
    assert.equal(dirname(resolve(root)), resolve(tmpdir()));
    assert.ok(root.split(/[\\/]/).at(-1).startsWith('buddy-history-index-'));
    rmSync(root, { recursive: true, force: true });
  });
  const write = (id, value = {}) => {
    mkdirSync(join(root, id), { recursive: true });
    writeFileSync(join(root, id, 'run.json'), JSON.stringify({ id, question: '历史问题',
      createdAt: '2026-12-02T01:00:00Z', status: 'completed', ...value }));
  };
  return { root, write };
}

test('restart reads only lightweight metadata for unchanged runs, never complete transcripts', t => {
  const { root, write } = fixture(t);
  write(first, { answer: '私有正文'.repeat(200000), traces: [{ output: '详细轨迹' }], team: { name: '专家团队' } });
  const before = readFileSync(join(root, first, 'run.json'));
  const initial = new HistoryStore(root).list();
  const cache = readFileSync(join(root, 'history-index.json'), 'utf8');
  assert.ok(cache.length < 2048);
  assert.equal(cache.includes('私有正文'), false);
  assert.equal(cache.includes('详细轨迹'), false);
  assert.equal(initial[0].teamName, '专家团队');
  const restarted = new HistoryStore(root, { readRun() { assert.fail('unchanged task must not load run.json'); } });
  assert.deepEqual(restarted.list(), initial);
  assert.deepEqual(readFileSync(join(root, first, 'run.json')), before);
});

test('changed, added, deleted and damaged runs refresh without dropping valid history', t => {
  const { root, write } = fixture(t);
  write(first);
  new HistoryStore(root).list();
  const reads = [];
  const store = new HistoryStore(root, { readRun(id) {
    reads.push(id);
    return JSON.parse(readFileSync(join(root, id, 'run.json'), 'utf8'));
  } });
  write(first, { question: '历史已修改' });
  utimesSync(join(root, first, 'run.json'), new Date('2026-12-03'), new Date('2026-12-03'));
  write(second, { createdAt: '2026-12-03T01:00:00Z' });
  assert.deepEqual(store.list().map(row => row.id), [second, first]);
  assert.deepEqual(reads.sort(), [first, second]);
  assert.equal(store.list()[1].question, '历史已修改');
  writeFileSync(join(root, second, 'run.json'), '{broken');
  assert.deepEqual(store.list().map(row => row.id), [first]);
  rmSync(join(root, first, 'run.json'));
  assert.deepEqual(store.list(), []);
});

test('pinning, 60-item ordering and interrupted status are recalculated from cached summaries', t => {
  const { root, write } = fixture(t);
  for (let index = 1; index <= 65; index++) {
    const id = index.toString(16).padStart(8, '0') + '-1111-4111-8111-111111111111';
    write(id, { createdAt: new Date(index * 1000).toISOString() });
  }
  write(first, { createdAt: '1970-01-01T00:00:00Z', status: 'running' });
  const store = new HistoryStore(root);
  const rows = store.list({ pinned: new Set([first]), activeId: first });
  assert.equal(rows.length, 60);
  assert.equal(rows[0].id, first);
  assert.equal(rows[0].status, 'running');
  const restarted = new HistoryStore(root, { readRun() { assert.fail('all 66 entries must be cached, including off-screen tasks'); } });
  assert.equal(restarted.list({ pinned: new Set([first]) })[0].status, 'interrupted');
  assert.equal(restarted.list().some(row => row.id === first), false);
});

test('bad or unwritable cache falls back safely and cannot prevent startup', t => {
  const { root, write } = fixture(t);
  write(first);
  writeFileSync(join(root, 'history-index.json'), 'broken');
  assert.equal(new HistoryStore(root).list()[0].id, first);
  rmSync(join(root, 'history-index.json'));
  mkdirSync(join(root, 'history-index.json'));
  assert.equal(new HistoryStore(root).list()[0].id, first);
  assert.equal(JSON.parse(readFileSync(join(root, first, 'run.json'), 'utf8')).question, '历史问题');
});

test('v1 index refreshes only old partial rows, keeping the previous inputs untouched',t=>{
  const {root,write}=fixture(t);
  write(first,{status:'partial',answer:'计算完成',coverage:{partial:true}});
  write(second,{status:'completed'});
  const path=join(root,'history-index.json');
  const before=readFileSync(join(root,first,'run.json'),'utf8');
  new HistoryStore(root).list();
  const old=JSON.parse(readFileSync(path,'utf8'));
  old.version=1;
  old.entries.find(e=>e.summary.id===first).summary.status='partial';
  writeFileSync(path,JSON.stringify(old));
  const reads=[];
  const history=new HistoryStore(root,{readRun(id){
    reads.push(id);
    return JSON.parse(readFileSync(join(root,id,'run.json'),'utf8'));
  }}).list();
  assert.deepEqual(reads,[first]);
  assert.equal(history.find(h=>h.id===first).status,'completed');
  assert.equal(readFileSync(join(root,first,'run.json'),'utf8'),before);
});
