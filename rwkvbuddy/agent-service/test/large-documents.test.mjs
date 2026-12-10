import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { zipSync, strToU8 } from 'fflate';
import { parseDocument, readAttachments } from '../src/attachments.mjs';
import { indexProject, projectTool } from '../src/project-workspace.mjs';
import { AgentRun } from '../src/engine.mjs';
import { DOCUMENT_READER_REVISION } from '../src/document-limits.mjs';

const body = Array.from({ length: 1600 }, (_, i) => `第${i + 1}段 ${'中文合同金额核对资料。'.repeat(24)}`).join('\n');
function docx() {
  const xml = '<w:document xmlns:w="w"><w:body>' + body.split('\n').map(p => `<w:p><w:r><w:t>${p}</w:t></w:r></w:p>`).join('') + '</w:body></w:document>';
  return zipSync({ 'word/document.xml': strToU8(xml) });
}
function largePdf() {
  const text = 'Financial record amount 12345. '.repeat(5);
  const objects = ['<< /Type /Catalog /Pages 2 0 R >>', '', '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'];
  const kids = [];
  for (let i = 0; i < 90; i++) {
    const page = objects.length + 1, content = page + 1;
    kids.push(`${page} 0 R`);
    objects.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents ${content} 0 R >>`);
    const stream = `BT /F1 6 Tf 20 770 Td 7 TL ${Array(90).fill(`(${text}) Tj T*`).join('\n')} (page-${i + 1}) Tj ET`;
    objects.push(`<< /Length ${Buffer.byteLength(stream)} >>\nstream\n${stream}\nendstream`);
  }
  objects[1] = `<< /Type /Pages /Kids [${kids.join(' ')}] /Count 90 >>`;
  let source = '%PDF-1.4\n'; const offsets = [0];
  for (const [i, obj] of objects.entries()) { offsets.push(Buffer.byteLength(source)); source += `${i + 1} 0 obj\n${obj}\nendobj\n`; }
  const start = Buffer.byteLength(source);
  source += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.slice(1).map(o => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${start}\n%%EOF`;
  return Buffer.from(source);
}
async function scratch(t) { const root = await mkdtemp(join(tmpdir(), 'buddy-large-documents-')); t.after(() => rm(root, { recursive: true, force: true })); return root; }

test('DOCX, PDF and text all accept extracted content above 1 MB without dropping their endings', async () => {
  assert.ok(Buffer.byteLength(body) > 1024 * 1024);
  for (const [extension, bytes, ending] of [
    ['.docx', docx(), '第1600段'], ['.pdf', largePdf(), 'page-90'], ['.txt', Buffer.from(body), '第1600段'], ['.csv', Buffer.from(body), '第1600段'],
  ]) {
    const result = await parseDocument(bytes, extension);
    assert.ok(Buffer.byteLength(result.content) > 1024 * 1024, extension);
    assert.ok(result.content.includes(ending), extension);
  }
});

test('large text is indexed and readable in directory mode, with a bounded model excerpt', async t => {
  const root = await scratch(t);
  await writeFile(join(root, '合同.txt'), body);
  const snapshot = await indexProject(root);
  assert.equal(snapshot.index['合同.txt'].readable, true);
  const first = await projectTool('read_file', { path: '合同.txt', lineCount: 2 }, snapshot, []);
  assert.equal(first.hasMore, true);
  assert.ok(first.text.length <= 16000);
  const last = await projectTool('read_file', { path: '合同.txt', startLine: first.totalLines, lineCount: 1 }, snapshot, []);
  assert.match(last.text, /第1600段/);
});

test('legacy binary DOC works as an attachment and directory document; damaged/encrypted files fail clearly', async t => {
  const root = await scratch(t);
  const bytes = await readFile(new URL('./fixtures/legacy-word/test01.doc', import.meta.url));
  const parsed = await parseDocument(bytes, '.doc');
  assert.match(parsed.content, /Unicode characters/);
  assert.ok(parsed.content.includes('😀'));
  assert.match(parsed.warnings.join(' '), /DOC 已本地提取/);
  const path = join(root, '旧合同.doc'); await writeFile(path, bytes);
  const selected = await readAttachments([path], join(root, 'inputs'));
  assert.equal(selected.attachments[0].status, 'parsed');
  assert.equal(selected.attachments[0].readerRevision, DOCUMENT_READER_REVISION);
  const snapshot = await indexProject(root);
  const result = await projectTool('read_file', { path: '旧合同.doc' }, snapshot, []);
  assert.match(result.text, /Unicode characters/);
  await assert.rejects(parseDocument(Buffer.from('not a doc'), '.doc'), /不是有效的.*DOC/);
  const encrypted = Buffer.from(bytes), fib = encrypted.indexOf(Buffer.from([0xec, 0xa5]));
  assert.ok(fib >= 0); encrypted.writeUInt16LE(encrypted.readUInt16LE(fib + 10) | 0x0100, fib + 10);
  await assert.rejects(parseDocument(encrypted, '.doc'), /DOC 已加密/);
});

test('the aggregate cache cap still rejects excess attachments and run logs identify the actual reader', async t => {
  const root = await scratch(t);
  const paths = [1, 2, 3].map(i => join(root, `${i}.txt`));
  await Promise.all(paths.map(p => writeFile(p, 'x'.repeat(6 * 1024 * 1024))));
  const data = await readAttachments(paths, join(root, 'inputs'));
  assert.equal(data.attachments.filter(a => a.status === 'parsed').length, 2);
  assert.match(data.attachments[2].error, /16 MB/);
  const state = await new AgentRun({ mode: 'local', sourceMode: 'text', question: '测试' }, join(root, 'runs'), () => {}).execute();
  assert.equal(state.documentReader.revision, DOCUMENT_READER_REVISION);
  assert.equal(state.documentReader.maxExtractedTextBytes, 8 * 1024 * 1024);
  assert.ok(state.documentReader.serviceDirectory.endsWith('agent-service'));
});
