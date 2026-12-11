import { spawn } from 'node:child_process';
import { existsSync, readFileSync, mkdirSync, writeFileSync, renameSync } from 'node:fs';
import { open, rm, stat, readdir, statfs } from 'node:fs/promises';
import { join, dirname, resolve, basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import { freemem, totalmem } from 'node:os';
import net from 'node:net';
import { setTimeout as delay } from 'node:timers/promises';
import { downloadAsset, fileSha256, downloadUrl } from './backend-download.mjs';
import { gufoRelease, modelAssets, inklingAssets, runtimeSources } from './gufo-catalog.mjs';
import { discoverGufo, validGufoArchive, importGufoFolder } from './gufo-discovery.mjs';
import { inspectGGUF } from './local-model.mjs';
import { loopbackFetch } from './loopback-http.mjs';

export function backendOptions(value = {}) {
  const context = Number(value.context ?? 65536), sessions = Number(value.sessions ?? 2);
  const cacheGB = Number(value.cacheGB ?? 2);
  if (!Number.isInteger(context) || context < 8192 || context > 262144) throw new Error('上下文范围为 8192–262144');
  if (!Number.isInteger(sessions) || sessions < 1 || sessions > 7) throw new Error('并发数范围为 1–7');
  if (!Number.isInteger(cacheGB) || cacheGB < 0 || cacheGB > 32) throw new Error('缓存大小范围为 0–32 GB');
  const model = String(value.model || 'inkling-2-mini').trim();
  if (!/^[\w./-]{1,120}$/.test(model)) throw new Error('模型名称请使用英文字母、数字、点、斜线或连字符');
  if (value.proxy && downloadUrl(value.proxy).protocol !== 'http:') throw new Error('下载代理请填写 HTTP 代理地址');
  return { context, sessions, cacheGB, model, autoStart: value.autoStart !== false };
}

async function availablePort(preferred) {
  for (let port = preferred; port < preferred + 30; port++) {
    const free = await new Promise(resolve => {
      const server = net.createServer();
      server.once('error', () => resolve(false));
      server.listen(port, '127.0.0.1', () => server.close(() => resolve(true)));
    });
    if (free) return port;
  }
  throw new Error('本机推理端口被占用，请关闭重复启动的应用后重试');
}

export class GufoBackend {
  constructor(root, emit, options = {}) {
    this.root = resolve(root); mkdirSync(this.root, { recursive: true });
    this.emit = emit;
    this.launch = options.launch || spawn;
    this.fetch = options.fetch || loopbackFetch;
    this.timeout = options.timeout ?? 15 * 60 * 1000;
    this.platform = options.platform ?? process.platform;
    this.arch = options.arch ?? process.arch;
    this.config = null; this.child = null; this.operation = null; this.lock = null;
    this.plan = null;
    this.releasing = null;
    this.logs = ''; this.lastProgress = 0; this.closed = false;
    try { this.config = JSON.parse(readFileSync(join(this.root, 'config.json'), 'utf8')); } catch {}
    try { this.plan = JSON.parse(readFileSync(join(this.root, 'plan.json'), 'utf8')); } catch {}
    try { this.logs = readFileSync(join(this.root, 'last-run.log'), 'utf8').slice(-16000); } catch {}
    this.state = { status: this.config ? 'stopped' : 'idle', message: this.config ? '本机推理尚未启动' : '尚未部署本机推理', busy: false };
  }
  runtimeDirectory() { return join(this.root, `runtime-${gufoRelease.version}`); }
  executable() { return join(this.runtimeDirectory(), 'gufo.exe'); }
  snapshot() {
    return { ...this.state, logs: this.logs, root: this.root, supported: this.platform === 'win32' && this.arch === 'x64',
      installed: existsSync(join(this.runtimeDirectory(), '.verified')), config: this.config, plan: this.plan,
      memoryGB: Math.round(totalmem() / 2 ** 30), freeMemoryGB: Math.round(freemem() / 2 ** 30),
      ...(this.state.status === 'ready' ? { profile: this.profile() } : {}) };
  }
  publish(patch = {}) { Object.assign(this.state, patch); this.emit(this.snapshot()); }
  log(value) {
    this.logs = (this.logs + String(value).replace(/\x1b\[[0-9;]*m/g, '')).slice(-16000);
    if (Date.now() - this.lastProgress > 300) {
      this.lastProgress = Date.now();
      try { if (this.lock) writeFileSync(join(this.root, 'last-run.log'), this.logs); } catch {}
      this.publish();
    }
  }
  progress(value) {
    if (Date.now() - this.lastProgress < 250 && value.bytes !== value.total) return;
    this.lastProgress = Date.now();
    this.publish({ status: value.phase, message: `${value.phase === 'verifying' ? '正在校验' : '正在下载'} ${value.name}`, progress: value });
  }
  save() {
    const file = join(this.root, 'config.json');
    writeFileSync(`${file}.tmp`, JSON.stringify(this.config, null, 2)); renameSync(`${file}.tmp`, file);
  }
  async acquire() {
    if (this.releasing) await this.releasing;
    if (this.lock) return;
    const path = join(this.root, 'instance.lock');
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        this.lock = await open(path, 'wx'); await this.lock.writeFile(String(process.pid)); return;
      } catch (error) {
        if (error.code !== 'EEXIST') throw error;
        const pid = Number(readFileSync(path, 'utf8'));
        let alive = false;
        if (Number.isInteger(pid) && pid > 0) { try { process.kill(pid, 0); alive = true; } catch (probe) { alive = probe.code !== 'ESRCH'; } }
        if (alive) throw new Error('另一个桌面端正在管理本机推理，请先关闭另一个应用窗口');
        await rm(path, { force: true });
      }
    }
    throw new Error('无法锁定后端目录，请重试');
  }
  async release() {
    if (this.releasing) return this.releasing;
    if (!this.lock) return;
    const lock = this.lock; this.lock = null;
    this.releasing = (async () => { await lock.close(); await rm(join(this.root, 'instance.lock'), { force: true }); })();
    try { await this.releasing; } finally { this.releasing = null; }
  }
  async exclusive(action) {
    if (this.closed) throw new Error('应用正在关闭');
    if (this.operation) throw new Error('后端操作正在进行，请等待或取消');
    if (this.platform !== 'win32' || this.arch !== 'x64') throw new Error('一键部署目前支持 Windows x64');
    const abort = new AbortController(); this.operation = abort;
    this.publish({ busy: true, progress: null });
    try { await this.acquire(); return await action(abort.signal); }
    catch (error) {
      await this.killChild();
      const cancelled = abort.signal.aborted;
      this.publish({ status: cancelled ? 'stopped' : 'failed', message: cancelled ? '操作已取消，可再次部署以继续下载' : error.message, progress: null });
      throw new Error(cancelled ? '操作已取消' : error.message);
    } finally {
      this.operation = null;
      if (!this.child) await this.release();
      this.publish({ busy: false });
    }
  }
  async installRuntime(options, signal) {
    if (existsSync(join(this.runtimeDirectory(), '.verified')) && existsSync(this.executable())) return;
    const space = await statfs(this.root);
    if (space.bavail * space.bsize < 3 * 2 ** 30) throw new Error('应用数据所在磁盘空间不足，安装推理组件需要至少 3 GB 可用空间');
    let archive = options.runtimeArchive;
    this.publish({ status: 'checking', message: '正在查找本机已有推理组件，优先复用文件', progress: null });
    const found = archive || options.runtimeFolder ? { archives: [], folders: [] } : await discoverGufo({ root: this.root, modelPath: options.modelPath });
    if (!archive && !options.runtimeFolder) {
      for (const candidate of found.archives) {
        signal.throwIfAborted();
        this.publish({ status: 'verifying', message: `正在校验本机安装包：${candidate}` });
        try {
          if (await validGufoArchive(candidate, signal)) { archive = candidate; break; }
        } catch (error) { signal.throwIfAborted(); this.log(`\n跳过本机安装包：${error.message}\n`); }
      }
    }
    if (!archive) {
      for (const folder of options.runtimeFolder ? [options.runtimeFolder] : found.folders) {
        signal.throwIfAborted();
        try {
          this.publish({ status: 'importing', message: `正在复用本机组件：${folder}`, progress: null });
          await importGufoFolder(folder, this.runtimeDirectory(), signal);
          writeFileSync(join(this.runtimeDirectory(), '.verified'), gufoRelease.sha256);
          this.log(`\n已复用本机 Gufo 组件：${folder}\n`);
          return;
        } catch (error) { signal.throwIfAborted(); if (options.runtimeFolder) throw error; this.log(`\n跳过已有组件：${error.message}\n`); }
      }
    }
    if (archive) {
      this.publish({ status: 'verifying', message: '正在校验本地 Gufo 安装包' });
      if (await fileSha256(archive, signal, bytes => this.progress({ phase: 'verifying', name: gufoRelease.name, bytes, total: gufoRelease.size })) !== gufoRelease.sha256)
        throw new Error(`安装包校验失败，请选择官方 ${gufoRelease.name}`);
    } else {
      archive = join(this.root, 'downloads', gufoRelease.name);
      let lastError;
      for (const asset of runtimeSources(options.runtimeMirror)) {
        try {
          this.log(`\n组件下载源：${asset.url.startsWith('https://github.com/') ? '官方 GitHub' : 'GitHub 镜像'}\n`);
          await downloadAsset(asset, archive, { signal, proxy: options.proxy, attempts: 1, progress: value => this.progress(value) });
          lastError = null; break;
        } catch (error) { signal.throwIfAborted(); lastError = error; }
      }
      if (lastError) throw lastError;
    }
    signal.throwIfAborted();
    this.publish({ status: 'extracting', message: '正在安装推理组件，请稍候', progress: null });
    const script = fileURLToPath(new URL('./extract-gufo.ps1', import.meta.url));
    await new Promise((resolve, reject) => {
      const child = this.launch('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script,
        '-Archive', archive, '-Destination', this.runtimeDirectory()], { windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'], signal });
      let error = '';
      child.stderr.on('data', chunk => { error = (error + chunk).slice(-2000); });
      child.once('error', reject); child.once('exit', code => code === 0 ? resolve() : reject(new Error(`安装组件失败：${error || code}`)));
    });
    // Official archives may wrap the runtime in one directory. Keep every DLL and license alongside the binary.
    if (!existsSync(this.executable())) {
      const folders = await readdir(this.runtimeDirectory(), { withFileTypes: true });
      const folder = folders.find(entry => entry.isDirectory() && existsSync(join(this.runtimeDirectory(), entry.name, 'gufo.exe')));
      if (folder) for (const name of await readdir(join(this.runtimeDirectory(), folder.name)))
        await import('node:fs/promises').then(fs => fs.rename(join(this.runtimeDirectory(), folder.name, name), join(this.runtimeDirectory(), name)));
    }
    if (!existsSync(this.executable())) throw new Error('安装包中未找到 gufo.exe');
    writeFileSync(join(this.runtimeDirectory(), '.verified'), gufoRelease.sha256);
  }
  async deploy(options) {
    return this.exclusive(async signal => {
      const settings = backendOptions(options);
      this.plan = { ...settings, source: options.source, mirror: options.mirror || 'modelscope', draft: options.draft !== false,
        modelPath: options.modelPath || '', visionPath: options.visionPath || '', draftPath: options.draftPath || '',
        downloadDirectory: options.downloadDirectory || '', runtimeArchive: options.runtimeArchive || '',
        runtimeFolder: options.runtimeFolder || '', runtimeMirror: options.runtimeMirror || 'auto',
        proxy: options.proxy || '', configureAccess: options.configureAccess !== false };
      const planFile = join(this.root, 'plan.json');
      writeFileSync(`${planFile}.tmp`, JSON.stringify(this.plan)); renameSync(`${planFile}.tmp`, planFile);
      this.publish({ status: 'preparing', message: '正在检查部署配置' });
      if (this.child) await this.killChild();
      this.logs = '';
      const paths = {};
      if (options.source === 'download') {
        const assets = modelAssets(options.mirror, options.draft !== false);
        const directory = options.downloadDirectory ? resolve(options.downloadDirectory)
          : options.modelPath && basename(options.modelPath) === inklingAssets[0].name ? dirname(resolve(options.modelPath)) : join(this.root, 'models', 'inkling-2-mini');
        mkdirSync(directory, { recursive: true });
        const space = await statfs(directory);
        let needed = 0;
        for (const asset of assets) needed += Math.max(0, asset.size - ((await stat(join(directory, asset.name)).catch(() => null))?.size ||
          (await stat(join(directory, asset.name + '.part')).catch(() => null))?.size || 0));
        if (space.bavail * space.bsize < needed + 3 * 2 ** 30) throw new Error('模型所在磁盘空间不足，请至少预留 22 GB 可用空间');
        for (const asset of assets) paths[asset.role] = await downloadAsset(asset, join(directory, asset.name), {
          signal, proxy: options.proxy, progress: value => this.progress(value) });
      } else if (options.source === 'local') {
        paths.modelPath = (await inspectGGUF(options.modelPath)).path;
        for (const role of ['visionPath', 'draftPath']) {
          if (role === 'draftPath' && options.draft === false) continue;
          const candidate = options[role] || join(dirname(paths.modelPath), inklingAssets.find(asset => asset.role === role).name);
          if (options[role] || existsSync(candidate)) paths[role] = (await inspectGGUF(candidate)).path;
        }
        if (settings.model === 'inkling-2-mini' && !paths.visionPath) throw new Error('Inkling 图片 OCR 需要 mmproj-BF16.gguf，请选择图片识别组件，或将其放到主模型同目录');
      } else throw new Error('请选择本地模型或网络下载');
      signal.throwIfAborted();
      await this.installRuntime(options, signal);
      if (options.configureAccess !== false) await this.allowLocalAccess(signal);
      this.config = { ...settings, ...paths, draftEnabled: options.draft !== false, port: this.config?.port || 18083 };
      this.save();
      return this.startModel(signal);
    });
  }
  async allowLocalAccess(signal, force = false) {
    const marker = join(this.runtimeDirectory(), '.loopback-enabled');
    if (!force && existsSync(marker)) return;
    this.publish({ status: 'permissions', message: '请完成 Windows 系统权限确认，以允许应用访问本机模型', progress: null });
    const script = fileURLToPath(new URL('./allow-gufo-loopback.ps1', import.meta.url));
    await new Promise((resolve, reject) => {
      const child = this.launch('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', script, '-Program', this.executable()],
        { windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'], signal });
      let detail = '';
      child.stderr.on('data', value => { detail = (detail + value).slice(-2000); });
      child.once('error', reject);
      child.once('exit', code => code === 0 ? resolve() : reject(new Error('未能配置本机访问权限。请接受 Windows 管理员权限确认，或联系本机管理员。' + (detail ? '\n' + detail : ''))));
    });
    writeFileSync(marker, 'localhost-only');
  }
  async repairAccess() {
    return this.exclusive(async signal => {
      if (!this.config || !existsSync(this.executable())) throw new Error('请先完成部署');
      await this.killChild();
      await this.allowLocalAccess(signal, true);
      return this.startModel(signal);
    });
  }
  async start() {
    if (this.state.status === 'ready' && this.child) return this.profile();
    return this.exclusive(signal => this.startModel(signal));
  }
  async startModel(signal) {
    if (!this.config || !existsSync(join(this.runtimeDirectory(), '.verified'))) throw new Error('请先完成部署');
    backendOptions(this.config);
    for (const key of ['modelPath', 'visionPath', 'draftPath']) if (this.config[key]) await inspectGGUF(this.config[key]);
    signal.throwIfAborted();
    const config = this.config;
    config.port = await availablePort(config.port || 18083); this.save();
    const args = ['serve', '--host', '127.0.0.1', '--port', String(config.port), '--sessions', String(config.sessions), '--max-request-bytes', '67108864', 'llm',
      '--model', config.modelPath, '--served-model-name', config.model, '--context', String(config.context),
      '--cache-ram-bytes', config.cacheGB ? String(config.cacheGB * 2 ** 30) : 'off'];
    if (config.visionPath) args.push('--mmproj', config.visionPath);
    if (config.draftPath) args.push('--dspark-model', config.draftPath);
    this.publish({ status: 'loading', message: '正在加载模型，首次加载可能需要几分钟', progress: null });
    const child = this.launch(this.executable(), args, { cwd: this.runtimeDirectory(), windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
    this.child = child;
    let exited = false, failure;
    child.stdout.on('data', chunk => this.log(chunk)); child.stderr.on('data', chunk => this.log(chunk));
    child.once('error', error => { failure = error; });
    child.once('exit', (code, sig) => {
      exited = true;
      if (this.child === child) {
        this.child = null;
        this.publish({ status: 'failed', message: `推理进程已退出（${code ?? sig}），请查看运行日志` });
        if (!this.operation) void this.release();
      }
    });
    const deadline = Date.now() + this.timeout;
    let connectionTimeouts = 0;
    while (Date.now() < deadline) {
      signal.throwIfAborted();
      if (failure) throw new Error(`无法启动推理：${failure.message}`);
      if (exited) throw new Error('模型加载失败，推理进程已退出，请查看运行日志');
      try {
        const response = await this.fetch(`http://127.0.0.1:${config.port}/ready`, { signal: AbortSignal.any([signal, AbortSignal.timeout(3000)]) });
        await response.body?.cancel();
        if (response.ok) {
          const modelsResponse = await this.fetch(`http://127.0.0.1:${config.port}/v1/models`, { signal: AbortSignal.any([signal, AbortSignal.timeout(3000)]) });
          const models = modelsResponse.ok ? await modelsResponse.json() : (await modelsResponse.body?.cancel(), {});
          if (models.data?.some(model => model.id === config.model)) {
            this.publish({ status: 'ready', message: '模型已加载，本机推理可用', progress: null }); return this.profile();
          }
        }
      } catch (error) {
        if (signal.aborted) throw error;
        if (error.code === 'ETIMEDOUT' || error.name === 'TimeoutError') connectionTimeouts++;
        if (connectionTimeouts >= 15) throw new Error('本机模型端口连接超时，可能被系统防火墙或安全软件阻止。请点击“修复本机访问权限”后重试，并查看运行日志。');
      }
      await delay(1000, undefined, { signal });
    }
    throw new Error('加载模型超过 15 分钟，请查看日志并降低上下文或并发数后重试');
  }
  profile() {
    const config = this.config;
    return { id: 'managed-gufo', name: '本机 Gufo', managedGufo: true, inferenceMode: 'online', protocol: 'chat',
      baseUrl: `http://127.0.0.1:${config.port}/v1`, model: config.model, concurrency: config.sessions,contextWindowTokens:config.context,
      apiKey: '', jsonOutput: true, enableThinking: false, maxTokens: Math.min(65536, Math.floor(config.context / 2)), requestTimeoutSeconds: 900 };
  }
  assertReady(config) {
    if (!config?.managedGufo) return;
    if (this.state.status !== 'ready' || !this.child) throw new Error(`本机推理未就绪：${this.state.message}。请在“部署本机推理”中启动。`);
    if (config.baseUrl !== this.profile().baseUrl || config.model !== this.config.model) throw new Error('本机推理配置已变化，请在“部署本机推理”中点击“启动并使用”更新连接');
  }
  cancel() { this.operation?.abort(); }
  async killChild() {
    const child = this.child; if (!child) return;
    this.child = null;
    const exited = new Promise(resolve => { child.once('exit', resolve); child.once('error', resolve); });
    child.kill();
    await Promise.race([exited, delay(5000)]);
    if (child.exitCode === null && child.signalCode === null) { this.child = child; throw new Error('推理进程未能停止，请关闭应用后重试'); }
    try { writeFileSync(join(this.root, 'last-run.log'), this.logs); } catch {}
  }
  async stop() {
    if (this.operation) throw new Error('请先取消当前部署或加载操作');
    return this.exclusive(async () => {
      await this.killChild(); this.publish({ status: 'stopped', message: '推理已停止，模型文件已保留', progress: null });
    });
  }
  async close() {
    this.closed = true; this.cancel();
    while (this.operation) await delay(50);
    await this.killChild(); await this.release();
  }
}
