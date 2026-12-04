import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, mkdir, writeFile, rm, readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { GufoBackend, backendOptions } from '../src/gufo-backend.mjs';

async function fixture(t, { loading = false, crash = false } = {}) {
  const root = await mkdtemp(join(tmpdir(), 'buddy-gufo-'));
  const runtime = join(root, 'runtime-0.38.1'); await mkdir(runtime);
  await writeFile(join(runtime, '.verified'), 'test'); await writeFile(join(runtime, 'gufo.exe'), 'fake');
  await writeFile(join(runtime, '.loopback-enabled'), 'test');
  const header = Buffer.alloc(64); header.write('GGUF'); header.writeUInt32LE(3, 4); header.writeBigUInt64LE(1n, 8);
  const modelPath = join(root, '主 模型.gguf'), visionPath = join(root, 'mmproj-BF16.gguf');
  await writeFile(modelPath, header); await writeFile(visionPath, header);
  const states = []; let args;
  const manager = new GufoBackend(root, state => states.push(state), { platform: 'win32', arch: 'x64', timeout: 3000,
    launch: (_, input) => { args = input; return spawn(process.execPath, ['-e', crash ? 'process.exit(5)' : 'setInterval(()=>{},1000)'], { windowsHide: true }); },
    fetch: async url => url.endsWith('/ready') ? new Response('', { status: loading ? 503 : 200 })
      : Response.json({ data: [{ id: 'inkling-2-mini' }] }) });
  t.after(async () => { await manager.close(); await rm(root, { recursive: true, force: true }); });
  return { root, manager, modelPath, visionPath, states, args: () => args };
}
test('local deployment discovers vision, awaits readiness, persists and only kills its own child', async t => {
  const { root, manager, modelPath, states, args } = await fixture(t);
  const profile = await manager.deploy({ source: 'local', modelPath, context: 262144, sessions: 4 });
  assert.equal(profile.managedGufo, true); assert.equal(profile.concurrency, 4); assert.equal(profile.inferenceMode, 'online');
  assert.ok(states.some(state => state.status === 'loading')); assert.equal(manager.snapshot().status, 'ready');
  assert.ok(args().includes('--mmproj')); assert.ok(args().includes('262144')); assert.ok(args().includes('127.0.0.1'));
  assert.equal(JSON.parse(await readFile(join(root, 'config.json'))).visionPath, join(root, 'mmproj-BF16.gguf'));
  assert.doesNotThrow(() => manager.assertReady(profile));
  const second = new GufoBackend(root, () => {}, { platform: 'win32', arch: 'x64' });
  await assert.rejects(second.start(), /另一个/); await second.close();
  await manager.stop(); assert.equal(manager.snapshot().status, 'stopped'); assert.equal(manager.child, null);
  assert.throws(() => manager.assertReady(profile), /未就绪/);
  assert.ok(await stat(modelPath)); assert.equal(await stat(join(root, 'instance.lock')).catch(() => null), null);
  await manager.start(); assert.equal(manager.snapshot().status, 'ready');
});
test('loading cannot be mistaken for ready and can be cancelled', async t => {
  const { manager, modelPath, states } = await fixture(t, { loading: true });
  const operation = manager.deploy({ source: 'local', modelPath });
  while (!manager.child) await new Promise(resolve => setTimeout(resolve, 10));
  assert.throws(() => manager.assertReady({ managedGufo: true }), /未就绪/);
  manager.cancel(); await assert.rejects(operation, /取消/);
  assert.equal(manager.snapshot().status, 'stopped'); assert.equal(manager.child, null);
  assert.ok(!states.some(state => state.status === 'ready'));
});
test('model crashes and invalid inputs surface actionable failures', async t => {
  const { manager, modelPath } = await fixture(t, { crash: true, loading: true });
  await assert.rejects(manager.deploy({ source: 'local', modelPath }), /退出/);
  assert.equal(manager.snapshot().status, 'failed'); assert.equal(manager.snapshot().busy, false);
  for (const value of [{ sessions: 0 }, { context: 999999 }, { cacheGB: -1 }, { model: 'bad\nname' }]) assert.throws(() => backendOptions(value));
  await rm(join(manager.root, 'mmproj-BF16.gguf'));
  await assert.rejects(manager.deploy({ source: 'local', modelPath }), /OCR 需要/);
});
