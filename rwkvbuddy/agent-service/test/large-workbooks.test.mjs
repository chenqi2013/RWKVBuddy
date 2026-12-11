import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { zipSync, strToU8 } from 'fflate';
import { parseDocument, readAttachments } from '../src/attachments.mjs';
import { indexProject, projectTool } from '../src/project-workspace.mjs';
import { workspaceFacts } from '../src/workspace.mjs';
import {estimateTokens,sourceTokenBudget} from '../src/source-context.mjs';

function workbook(rows = 1100, value = '中文数据'.repeat(120), styledRows = 0) {
  const cells = Array.from({ length: rows }, (_, i) => `<row r="${i + 1}"><c r="A${i + 1}" t="s"><v>0</v></c></row>`).join('');
  const blanks = Array.from({ length: styledRows }, (_, i) => `<row r="${rows + i + 1}"><c r="B${rows + i + 1}" s="1"/></row>`).join('');
  return zipSync(Object.fromEntries(Object.entries({
    'xl/workbook.xml': '<workbook xmlns:r="r"><sheets><sheet name="销售" r:id="rId1"/></sheets></workbook>',
    'xl/_rels/workbook.xml.rels': '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
    'xl/sharedStrings.xml': `<sst><si><t>${value}</t></si></sst>`,
    'xl/worksheets/sheet1.xml': `<worksheet><sheetData>${cells}${blanks}<row><c r="C60000"><v>0</v></c><c r="D60000"><f>1-1</f><v>0</v></c></row></sheetData></worksheet>`,
  }).map(([name, xml]) => [name, strToU8(xml)])));
}
async function scratch(t) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-large-workbook-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  return root;
}

test('selected Chinese workbooks over 1 MB keep complete text, exceed the old 4 MB total and send bounded excerpts', async t => {
  const root = await scratch(t);
  const paths = [1, 2, 3].map(i => join(root, `销售${i}.xlsx`));
  const bytes = workbook();
  await Promise.all(paths.map(path => writeFile(path, bytes)));
  const snapshot = await readAttachments(paths, join(root, 'run'));
  const files = Object.values(snapshot.files);
  assert.equal(snapshot.attachments.filter(a => a.status === 'parsed').length, 3);
  assert.ok(files.every(f => f.content.length < 1024 * 1024 && Buffer.byteLength(f.content) > 1024 * 1024));
  assert.ok(files.reduce((sum, f) => sum + Buffer.byteLength(f.content), 0) > 4 * 1024 * 1024);
  assert.ok(files.every(f => f.content.includes('A1100=') && f.content.endsWith('C60000=0\tD60000==1-1 [缓存值：0]')));
  const sources=workspaceFacts(snapshot).files;
  assert.ok(sources.every(f=>!f.textComplete&&f.totalCharacters>f.providedCharacters));
  assert.ok(estimateTokens(sources)<=sourceTokenBudget());
});

test('directory reads accept a large workbook and can read its final rows without sending the whole file', async t => {
  const root = await scratch(t);
  await writeFile(join(root, '销售.xlsx'), workbook());
  const snapshot = await indexProject(root);
  const first = await projectTool('read_file', { path: '销售.xlsx', lineCount: 2 }, snapshot, []);
  assert.ok(first.hasMore);
  assert.ok(first.text.length <= 16000);
  const last = await projectTool('read_file', { path: '销售.xlsx', startLine: first.totalLines, lineCount: 1 }, snapshot, []);
  assert.match(last.text, /C60000=0\tD60000==1-1 \[缓存值：0\]/);
  assert.equal(last.hasMore, false);
});

test('style-only empty cells do not consume cell budget; zero values and formulas remain intact', async () => {
  const parsed = await parseDocument(workbook(1, '销售', 50000), '.xlsx');
  assert.equal(parsed.content.split('\n').length, 3);
  assert.match(parsed.content, /A1=销售/);
  assert.doesNotMatch(parsed.content, /B\d+=/);
  assert.match(parsed.content, /C60000=0\tD60000==1-1 \[缓存值：0\]/);
});

test('workbooks and ordinary text share the bounded 8 MB extraction limit', async () => {
  await assert.rejects(parseDocument(workbook(300, 'a'.repeat(32760)), '.xlsx'), /8 MB/);
  await assert.rejects(parseDocument(Buffer.alloc(8 * 1024 * 1024 + 1, 65), '.txt'), /8 MB/);
});
