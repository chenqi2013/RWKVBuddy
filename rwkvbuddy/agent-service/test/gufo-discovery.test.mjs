import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, readFile, stat, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createHash } from 'node:crypto';
import { discoverGufo, validGufoArchive, importGufoFolder } from '../src/gufo-discovery.mjs';
import { gufoRelease, runtimeSources } from '../src/gufo-catalog.mjs';

test('discovers existing archives and portable installations in bounded locations', async t => {
  const root = await mkdtemp(join(tmpdir(), 'buddy-gufo-discovery-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const stock = join(root, 'gufo-local', 'stock-v0.38.1'); await mkdir(stock, { recursive: true });
  const archive = join(root, 'gufo-local', gufoRelease.name);
  await writeFile(archive, 'archive'); await writeFile(join(stock, 'gufo.exe'), 'executable');
  const ignored = join(root, 'unrelated', 'gufo-deep'); await mkdir(ignored, { recursive: true }); await writeFile(join(ignored, 'gufo.exe'), 'ignored');
  const found = await discoverGufo({ home: root });
  assert.deepEqual(found.archives, [archive]); assert.deepEqual(found.folders, [stock]);
  const bytes = Buffer.from('archive'), sha256 = createHash('sha256').update(bytes).digest('hex');
  assert.equal(await validGufoArchive(archive, undefined, { size: bytes.length, sha256 }), true);
  assert.equal(await validGufoArchive(archive, undefined, { size: bytes.length, sha256: 'bad' }), false);
});
test('imports verified runtime and dependencies without copying models or user settings', async t => {
  const root = await mkdtemp(join(tmpdir(), 'buddy-gufo-import-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const source = join(root, 'source'), target = join(root, 'managed'); await mkdir(join(source, 'rocblas'), { recursive: true });
  await writeFile(join(source, 'gufo.exe'), 'binary'); await writeFile(join(source, 'gpu.dll'), 'dependency');
  await writeFile(join(source, 'rocblas', 'kernel.dat'), 'kernel'); await writeFile(join(source, 'LICENSE'), 'license');
  await writeFile(join(source, 'model.gguf'), 'model'); await writeFile(join(source, 'config.json'), 'secret');
  const hash = createHash('sha256').update('binary').digest('hex');
  await assert.rejects(importGufoFolder(source, target, undefined, 'invalid'), /校验不符/);
  await importGufoFolder(source, target, undefined, hash);
  assert.equal(await readFile(join(target, 'gpu.dll'), 'utf8'), 'dependency');
  assert.equal(await readFile(join(target, 'rocblas', 'kernel.dat'), 'utf8'), 'kernel');
  assert.equal(await stat(join(target, 'model.gguf')).catch(() => null), null);
  assert.equal(await stat(join(target, 'config.json')).catch(() => null), null);
  assert.equal(await readFile(join(source, 'model.gguf'), 'utf8'), 'model');
  const abort = AbortSignal.abort();
  await assert.rejects(importGufoFolder(source, target, abort, hash), /abort/i);
});
test('mirror fallback retains the official digest and supports official-only downloads', () => {
  assert.equal(runtimeSources('auto')[0].url.startsWith('https://ghfast.top/'), true);
  assert.equal(runtimeSources('auto')[1].url, gufoRelease.url);
  assert.ok(runtimeSources('auto').every(asset => asset.sha256 === gufoRelease.sha256));
  assert.equal(runtimeSources('github').length, 1);
  assert.throws(() => runtimeSources('unknown'));
});
