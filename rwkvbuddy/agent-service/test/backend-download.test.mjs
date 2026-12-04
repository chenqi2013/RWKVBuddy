import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, writeFile, readFile, rm, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createHash } from 'node:crypto';
import { downloadAsset, downloadUrl } from '../src/backend-download.mjs';

const content = Buffer.alloc(65536, 'model');
const sha256 = createHash('sha256').update(content).digest('hex');
async function fixture(t, handler) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-download-'));
  const server = createServer(handler);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); await rm(root, { recursive: true, force: true }); });
  return { root, target: join(root, 'model.gguf'), asset: { name: 'model.gguf', size: content.length, sha256, url: `http://127.0.0.1:${server.address().port}/model` } };
}
test('resumes a partial download, verifies the hash and reuses completed files', async t => {
  let calls = 0;
  const { asset, target } = await fixture(t, (req, res) => {
    assert.equal(req.headers['user-agent'], 'GufoDeployment/1.0');
    calls++; assert.equal(req.headers.range, 'bytes=1024-'); assert.equal(req.headers['if-range'], 'version1');
    res.writeHead(206, { 'Content-Range': `bytes 1024-${content.length - 1}/${content.length}`, 'Content-Length': content.length - 1024, ETag: 'version1' });
    res.end(content.subarray(1024));
  });
  await writeFile(target + '.part', content.subarray(0, 1024));
  await writeFile(target + '.part.json', JSON.stringify({ url: asset.url, etag: 'version1' }));
  const phases = new Set();
  await downloadAsset(asset, target, { progress: value => phases.add(value.phase) });
  assert.deepEqual(await readFile(target), content); assert.deepEqual([...phases].sort(), ['downloading', 'verifying']);
  await downloadAsset(asset, target); assert.equal(calls, 1);
});
test('servers ignoring Range restart safely and redirects are followed', async t => {
  const { asset, target } = await fixture(t, (req, res) => {
    if (req.url === '/model') { res.writeHead(302, { Location: '/actual' }); res.end(); }
    else { res.writeHead(200, { 'Content-Length': content.length }); res.end(content); }
  });
  await writeFile(target + '.part', content.subarray(0, 100));
  await writeFile(target + '.part.json', JSON.stringify({ url: asset.url }));
  await downloadAsset(asset, target); assert.deepEqual(await readFile(target), content);
});
test('switching mirrors preserves partial bytes for the same pinned model', async t => {
  const { asset, target } = await fixture(t, (req, res) => {
    assert.equal(req.headers.range, 'bytes=1024-');
    assert.equal(req.headers['if-range'], undefined);
    res.writeHead(206, { 'Content-Range': `bytes 1024-${content.length - 1}/${content.length}`, 'Content-Length': content.length - 1024, ETag: 'new-mirror' });
    res.end(content.subarray(1024));
  });
  await writeFile(target + '.part', content.subarray(0,1024));
  await writeFile(target + '.part.json', JSON.stringify({url:'https://previous-mirror/model',etag:'old-mirror',sha256,size:content.length}));
  await downloadAsset(asset,target); assert.deepEqual(await readFile(target),content);
});
test('bad hashes never produce an installed model', async t => {
  const { asset, target } = await fixture(t, (_, res) => { res.end(Buffer.alloc(content.length)); });
  await assert.rejects(downloadAsset(asset, target, { attempts: 1 }), /校验失败/);
  assert.equal(await stat(target).catch(() => null), null);
});
test('cancelled downloads preserve the verified offset for a later retry', async t => {
  const { asset, target } = await fixture(t, (_, res) => { res.writeHead(200, { 'Content-Length': content.length }); res.write(content.subarray(0, 1024)); });
  const abort = new AbortController();
  await assert.rejects(downloadAsset(asset, target, { signal: abort.signal, progress: value => { if (value.bytes) abort.abort(); } }), /abort/i);
  assert.equal((await stat(target + '.part')).size, 1024);
  assert.equal(await stat(target).catch(() => null), null);
});
test('rejects unsafe URL schemes, credentials and file names', async t => {
  assert.throws(() => downloadUrl('file:///C:/Windows/a'), /HTTP/);
  assert.throws(() => downloadUrl('https://user:secret@example.com/'), /HTTP/);
  await assert.rejects(downloadAsset({ name: '../bad', url: 'https://example.com' }, 'unused'), /文件名/);
});
