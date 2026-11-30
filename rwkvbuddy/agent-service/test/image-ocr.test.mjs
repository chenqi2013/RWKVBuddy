import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, writeFile, readFile, rm, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { parseDocument, readAttachments } from '../src/attachments.mjs';
import { indexProject, prepareDocuments, documentFacts, projectTool, projectCoverage } from '../src/project-workspace.mjs';
import { AgentRun } from '../src/engine.mjs';

const windows = process.platform === 'win32';
async function fixture(t) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-ocr-test-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const source = join(root, 'invoice.png');
  const script = `$ProgressPreference = 'SilentlyContinue'; Add-Type -AssemblyName System.Drawing
    $bitmap = [Drawing.Bitmap]::new(1400, 400)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.Clear([Drawing.Color]::White)
    $font = [Drawing.Font]::new('Arial', 42)
    $graphics.DrawString('INVOICE TOTAL 12345.67', $font, [Drawing.Brushes]::Black, 40, 40)
    $graphics.DrawString('DATE 2026-11-30', $font, [Drawing.Brushes]::Black, 40, 160)
    $bitmap.Save('${source.replaceAll("'", "''")}', [Drawing.Imaging.ImageFormat]::Png)
    $font.Dispose(); $graphics.Dispose(); $bitmap.Dispose()`;
  execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')], { windowsHide: true });
  return { root, source, bytes: await readFile(source) };
}

test('Windows OCR reads real image amounts and dates and selected attachments preserve provenance', { skip: !windows }, async t => {
  const { root, source } = await fixture(t);
  const snapshot = await readAttachments([source], join(root, 'runs'));
  const file = Object.values(snapshot.files)[0];
  assert.match(file.content.replaceAll(' ', ''), /12345[.,．]67/);
  assert.match(file.content.replaceAll(' ', ''), /2026[-.．]11[-.．]30/);
  assert.equal(file.extracted, true);
  assert.equal(file.ocr.engine, 'Windows.Media.Ocr');
  assert.ok(snapshot.warnings.some(warning => /小数点/.test(warning)));
  assert.equal(snapshot.attachments[0].ocr.engine, file.ocr.engine);
  assert.equal(snapshot.attachments[0].status, 'parsed');
});

test('image-only directory supplies OCR text to every expert, records real reads and reuses snapshot', { skip: !windows }, async t => {
  const { root, source, bytes } = await fixture(t);
  await writeFile(join(root, 'copy.png'), bytes);
  const snapshot = await indexProject(root);
  assert.equal(snapshot.workspaceKind, 'documents');
  await prepareDocuments(snapshot);
  const facts = documentFacts(snapshot);
  assert.equal(facts.files.length, 2);
  assert.ok(facts.evidence.every(item => item.ocr));
  assert.equal(projectCoverage(snapshot).ocr, 2);
  assert.equal(projectCoverage(snapshot).duplicates.length, 1);
  await rm(source);
  const result = await projectTool('read_file', { path: 'invoice.png' }, snapshot, facts.evidence);
  assert.match(result.text.replaceAll(' ', ''), /12345[.,．]67/);
  await rm(join(root, 'copy.png'));
  const saved = join(root, 'snapshot.json');
  await writeFile(saved, JSON.stringify(snapshot));
  const seen = [];
  const provider = { generate: async (_instruction, payload) => {
    seen.push(payload.member.id);
    assert.match(payload.sourceTexts[0].excerpt.replaceAll(' ', ''), /12345[.,．]67/);
    assert.equal(payload.sourceTexts[0].ocr.engine, 'Windows.Media.Ocr');
    return { answer: '识别金额 12345.67；OCR 数字需对照原图核验。[E1]' };
  } };
  const state = await new AgentRun({ question: '分析票据 @全体', mode: 'rwkv', reuseSnapshot: saved,
    team: { name: '财务', speakingMode: 'parallel', members: [
      { id: 'finance', name: '财务', prompt: '核对金额' }, { id: 'risk', name: '风险', prompt: '检查局限' },
    ] } }, join(root, 'runs'), () => {}, { provider }).execute();
  assert.equal(state.status, 'completed', state.error);
  assert.deepEqual(new Set(seen), new Set(['finance', 'risk', 'host']));
  assert.ok(state.messages.every(message => message.status === 'completed'));
  assert.match(state.report, /OCR/);
});

test('OCR cancellation releases temporary files and corrupt images never become evidence', { skip: !windows }, async t => {
  const { root, bytes } = await fixture(t);
  const before = new Set((await readdir(tmpdir())).filter(name => name.startsWith('buddy-ocr-')));
  const controller = new AbortController();
  const pending = parseDocument(bytes, '.png', controller.signal);
  setTimeout(() => controller.abort(), 50);
  await assert.rejects(pending, { name: 'AbortError' });
  const after = (await readdir(tmpdir())).filter(name => name.startsWith('buddy-ocr-') && !before.has(name));
  assert.deepEqual(after, []);
  await writeFile(join(root, 'bad.png'), 'not an image');
  await writeFile(join(root, 'good.txt'), 'available text');
  const snapshot = await readAttachments([join(root, 'bad.png'), join(root, 'good.txt')], join(root, 'data'));
  assert.equal(snapshot.attachments[0].status, 'rejected');
  assert.match(snapshot.attachments[0].error, /OCR/);
  assert.equal(Object.keys(snapshot.files).length, 1);
});
