import { readdir, stat, mkdir, cp, lstat } from 'node:fs/promises';
import { join, dirname, resolve, extname } from 'node:path';
import { homedir } from 'node:os';
import { gufoRelease } from './gufo-catalog.mjs';
import { fileSha256 } from './backend-download.mjs';

// Bounded search of common installation locations; never scan the entire disk.
export async function discoverGufo({ home = homedir(), root, modelPath = '', extra = [] } = {}) {
  const roots = [root, root && join(root, 'downloads'), join(home, 'Downloads'), join(home, 'Desktop'), ...extra];
  if (modelPath) roots.push(dirname(resolve(modelPath)), dirname(dirname(resolve(modelPath))));
  for (const entry of await readdir(home, { withFileTypes: true }).catch(() => []))
    if (entry.isDirectory() && !entry.isSymbolicLink() && /gufo|rwkvbuddy|tecno/i.test(entry.name)) roots.push(join(home, entry.name));
  const seen = new Set(), archives = [], folders = [];
  async function visit(path, depth) {
    if (!path || seen.has(resolve(path)) || seen.size >= 100) return;
    seen.add(resolve(path));
    const entries = await readdir(path, { withFileTypes: true }).catch(() => []);
    if (entries.some(entry => entry.isFile() && entry.name.toLowerCase() === 'gufo.exe')) folders.push(resolve(path));
    for (const entry of entries.slice(0, 2000)) {
      if (entry.isSymbolicLink()) continue;
      const target = join(path, entry.name);
      if (entry.isFile() && [gufoRelease.name.toLowerCase(), 'gufo.zip'].includes(entry.name.toLowerCase())) archives.push(resolve(target));
      if (depth > 0 && entry.isDirectory() && /^(gufo|stock|runtime|rwkvbuddy|tecno|downloads|bin)/i.test(entry.name)) await visit(target, depth - 1);
    }
  }
  for (const path of roots) await visit(path, 2);
  return { archives: [...new Set(archives)], folders: [...new Set(folders)] };
}

export async function validGufoArchive(path, signal, release = gufoRelease) {
  return (await stat(path).catch(() => null))?.size === release.size && await fileSha256(path, signal) === release.sha256;
}

export async function importGufoFolder(source, destination, signal, executableHash = gufoRelease.executableSha256) {
  if (resolve(source) === resolve(destination)) throw new Error('请选择应用管理目录之外的已有 Gufo 文件夹');
  if (await fileSha256(join(source, 'gufo.exe'), signal) !== executableHash) throw new Error('已有 Gufo 版本或校验不符，请选择官方 0.38.1 Windows x64 组件');
  const entries = await readdir(source, { withFileTypes: true });
  if (!entries.some(entry => entry.isFile() && extname(entry.name).toLowerCase() === '.dll')) throw new Error('组件缺少 DLL，请选择完整 Gufo 文件夹');
  await mkdir(destination, { recursive: true });
  for (const entry of entries) {
    signal?.throwIfAborted();
    if (entry.isSymbolicLink()) continue;
    const runtimeFile = entry.isFile() && (extname(entry.name).toLowerCase() === '.dll' || entry.name.toLowerCase() === 'gufo.exe' || /license|notice|copying|readme/i.test(entry.name)
      || ['llvm-openmp-version.txt', 'xrt-version.txt', 'gufo-video-libraries.txt'].includes(entry.name.toLowerCase()));
    const runtimeDirectory = entry.isDirectory() && ['hipblaslt', 'npu', 'rocblas', 'share', 'third-party'].includes(entry.name);
    if (runtimeFile || runtimeDirectory) await cp(join(source, entry.name), join(destination, entry.name), { recursive: true,
      filter: async path => { signal?.throwIfAborted(); return !(await lstat(path)).isSymbolicLink(); } });
  }
}
