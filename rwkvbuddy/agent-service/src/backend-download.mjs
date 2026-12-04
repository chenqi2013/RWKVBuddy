import http from 'node:http';
import https from 'node:https';
import tls from 'node:tls';
import { createReadStream } from 'node:fs';
import { mkdir, open, readFile, writeFile, stat, rename, rm } from 'node:fs/promises';
import { basename, dirname } from 'node:path';
import { createHash } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';

export function downloadUrl(value) {
  const url = new URL(value);
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) throw new Error('下载地址须为不含账号密码的 HTTP(S) 地址');
  return url;
}

async function response(url, { proxy = '', signal, headers = {} }, redirects = 0) {
  signal?.throwIfAborted();
  const target = downloadUrl(url);
  let agent;
  let requestTarget = target;
  const options = { headers: { 'Accept-Encoding': 'identity', 'User-Agent': 'GufoDeployment/1.0', ...headers }, signal };
  if (proxy) {
    const tunnel = downloadUrl(proxy);
    if (tunnel.protocol !== 'http:') throw new Error('下载代理请填写 HTTP 代理，例如 http://127.0.0.1:7890');
    if (target.protocol === 'https:') {
      const socket = await new Promise((resolve, reject) => {
        const req = http.request(tunnel, { method: 'CONNECT', path: `${target.hostname}:${target.port || 443}`, signal });
        req.setTimeout(60000, () => req.destroy(new Error('代理连接超时')));
        req.once('error', reject);
        req.once('connect', (res, connection, head) => {
          if (res.statusCode !== 200) { connection.destroy(); reject(new Error(`代理 HTTP ${res.statusCode}`)); return; }
          if (head.length) connection.unshift(head);
          resolve(connection);
        });
        req.end();
      });
      agent = new https.Agent({ keepAlive: false });
      agent.createConnection = () => tls.connect({ socket, servername: target.hostname });
      options.agent = agent;
    } else {
      requestTarget = tunnel;
      options.path = target.href;
      options.headers.Host = target.host;
    }
  }
  const res = await new Promise((resolve, reject) => {
    const req = (requestTarget.protocol === 'https:' ? https : http).get(requestTarget, options, resolve);
    req.setTimeout(60000, () => req.destroy(new Error('下载无数据超过 60 秒，请检查网络或代理')));
    req.once('error', error => { agent?.destroy(); reject(error); });
  });
  res.once('close', () => agent?.destroy());
  if ([301, 302, 303, 307, 308].includes(res.statusCode)) {
    const location = res.headers.location;
    res.destroy();
    if (!location || redirects >= 10) throw new Error('下载地址重定向无效');
    const next = downloadUrl(new URL(location, target));
    if (target.protocol === 'https:' && next.protocol !== 'https:') throw new Error('下载重定向不能降级为 HTTP');
    return response(next.href, { proxy, signal, headers }, redirects + 1);
  }
  return res;
}

export async function fileSha256(path, signal, onProgress = () => {}) {
  const hash = createHash('sha256');
  let bytes = 0;
  for await (const chunk of createReadStream(path, { highWaterMark: 8 * 1024 * 1024, signal })) {
    hash.update(chunk); bytes += chunk.length; onProgress(bytes);
  }
  return hash.digest('hex');
}

export async function downloadAsset(asset, target, { signal, proxy = '', progress = () => {}, attempts = 3 } = {}) {
  if (basename(asset.name) !== asset.name || asset.name.startsWith('.')) throw new Error('下载文件名无效');
  downloadUrl(asset.url);
  await mkdir(dirname(target), { recursive: true });
  const verified = async path => {
    const info = await stat(path).catch(() => null);
    if (!info || (asset.size && info.size !== asset.size)) return false;
    if (!asset.sha256) return true;
    progress({ phase: 'verifying', name: asset.name, bytes: 0, total: info.size });
    return await fileSha256(path, signal, bytes => progress({ phase: 'verifying', name: asset.name, bytes, total: info.size })) === asset.sha256;
  };
  if (await stat(target).catch(() => null)) {
    if (!await verified(target)) throw new Error(`${asset.name} 已存在但校验不符，请选择其他模型目录或移走损坏文件后重试`);
    return target;
  }
  const partial = `${target}.part`;
  const metadata = `${partial}.json`;
  let saved = {};
  try { saved = JSON.parse(await readFile(metadata, 'utf8')); } catch {}
  if (saved.url !== asset.url) {
    // Mirrors host identical pinned content; only their ETags differ.
    if (!asset.sha256 || saved.sha256 !== asset.sha256 || saved.size !== asset.size) await rm(partial, { force: true });
    saved = {};
  }
  for (let attempt = 0; attempt < attempts; attempt++) {
    signal?.throwIfAborted();
    try {
      let offset = (await stat(partial).catch(() => null))?.size || 0;
      if (asset.size && offset > asset.size) { await rm(partial, { force: true }); offset = 0; saved = {}; }
      if (!asset.size || offset !== asset.size) {
        const headers = { Range: `bytes=${offset}-`, ...(offset && saved.etag ? { 'If-Range': saved.etag } : {}) };
        const res = await response(asset.url, { proxy, signal, headers });
        if (![200, 206].includes(res.statusCode)) { res.destroy(); throw new Error(`下载 ${asset.name} 返回 HTTP ${res.statusCode}`); }
        if (res.statusCode === 200) offset = 0;
        const range = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(res.headers['content-range'] || '');
        if (res.statusCode === 206 && (!range || Number(range[1]) !== offset || (asset.size && Number(range[3]) !== asset.size))) {
          res.destroy(); throw new Error('服务器返回的续传范围不匹配');
        }
        if (offset && saved.etag && res.headers.etag && saved.etag !== res.headers.etag) {
          res.destroy(); await rm(partial, { force: true }); saved = {}; throw new Error('下载文件版本改变，正在从头重试');
        }
        saved = { url: asset.url, etag: res.headers.etag || '', sha256: asset.sha256, size: asset.size };
        await writeFile(metadata, JSON.stringify(saved));
        const length = Number(res.headers['content-length']);
        const total = asset.size || (range ? Number(range[3]) : Number.isSafeInteger(length) && length > 0 ? offset + length : null);
        const file = await open(partial, offset ? 'a' : 'w');
        let bytes = offset;
        try {
          for await (const chunk of res) {
            signal?.throwIfAborted();
            bytes += chunk.length;
            if (total && bytes > total) throw new Error('下载文件超过预期大小');
            await file.writeFile(chunk);
            progress({ phase: 'downloading', name: asset.name, bytes, total });
          }
        } finally { res.destroy(); await file.close(); }
        if (total && bytes !== total) throw new Error('下载不完整，正在续传');
        if (bytes < 24) throw new Error('下载文件过小');
      }
      if (!await verified(partial)) {
        await rm(partial, { force: true }); throw new Error(`${asset.name} SHA-256 校验失败，正在重新下载`);
      }
      await rename(partial, target);
      await rm(metadata, { force: true });
      return target;
    } catch (error) {
      signal?.throwIfAborted();
      if (attempt === attempts - 1) throw error;
      await delay(500 * (attempt + 1), undefined, { signal });
    }
  }
}
