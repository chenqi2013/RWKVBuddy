import { createOcrProgress } from './image-ocr.mjs';
import { readdir, lstat, realpath, open } from 'node:fs/promises';
import { resolve, join, relative, extname, dirname, basename, isAbsolute } from 'node:path';
import { skip, extensions, manifestNames, sourcePriority, ignoredPaths, hash } from './workspace.mjs';
import { calculate } from './analysis-tools.mjs';
import { Pool, checkAbort } from './runtime.mjs';
import { parseDocument, imageExtensions } from './attachments.mjs';
import { MAX_SNAPSHOT_TEXT_BYTES, MAX_DOCUMENT_TEXT_BYTES } from './document-limits.mjs';
import { contentCoverage } from './content-coverage.mjs';

const documents = new Set(['.pdf', '.doc', '.docx', '.xlsx', ...imageExtensions]);
const prose = new Set(['.txt', '.md', '.csv', '.tsv', ...documents]);
const pendingReads = new WeakMap();
// Image results, including failures, belong to this snapshot only. Later copies
// must not start another OCR request after the first extraction has settled.
const snapshotExtractions = new WeakMap();

export function promptWorkspace(question) {
  const text = question.trim();
  const quoted = text.match(/^["'`]((?:\/|[A-Za-z]:[\\/]).+?)["'`]/);
  if (quoted) return quoted[1];
  if (!/^(?:\/(?!\/)|[A-Za-z]:[\\/])/.test(text)) return '';
  return text.split(/[\r\n]|\s+(?=[\u3400-\u9fff])|[，,；;]/)[0].replace(/\\$/, '').trimEnd();
}
export async function resolveProjectPath(path) {
  try { const root = await realpath(resolve(path)); if (!(await lstat(root)).isDirectory()) throw new Error('不是目录'); return { root, corrected: false }; } catch (error) {
    const clean = path.replace(/\\$/, '');
    const parent = dirname(resolve(clean));
    const names = await readdir(parent).catch(() => []);
    const matches = names.filter((name) => name.trimEnd() === basename(clean).trimEnd());
    if (matches.length === 1) {
      const root = await realpath(join(parent, matches[0]));
      if ((await lstat(root)).isDirectory()) return { root, corrected: root !== resolve(path) };
    }
    throw new Error(`目录不存在或无法访问：${path}。请检查路径或重新选择目录。`);
  }
}
export async function indexProject(path, signal, send = () => {}) {
  const { root } = await resolveProjectPath(path);
  const index = {};
  const warnings = [];
  const queue = [{ path: '', depth: 0 }];
  let visited = 0;
  outer: for (const dir of queue) {
    checkAbort(signal);
    let entries;
    try {
      const directoryPath = join(root, dir.path);
      if (await realpath(directoryPath) !== directoryPath) { warnings.push(`跳过已变化的目录：${dir.path}`); continue; }
      entries = await readdir(directoryPath, { withFileTypes: true });
    }
    catch { warnings.push(`无法索引目录：${dir.path}`); continue; }
    entries.sort((a, b) => a.name.localeCompare(b.name));
    const visible = entries.filter((e) => !e.name.startsWith('.') && !skip.has(e.name) && !/(secret|credential|token|password|private[-_]?key|^default-connection\.json$)/i.test(e.name));
    const ignored = await ignoredPaths(root, visible.map((e) => join(dir.path, e.name).replaceAll('\\', '/')), signal);
    for (const entry of visible) {
      checkAbort(signal);
      if (++visited > 20000) { warnings.push('目录索引达到 20000 项上限；未索引的内容无法读取。'); break outer; }
      const name = join(dir.path, entry.name).replaceAll('\\', '/');
      if (ignored.has(name) || entry.isSymbolicLink()) continue;
      if (entry.isDirectory()) {
        index[name] = { type: 'directory' };
        if (dir.depth < 16) queue.push({ path: name, depth: dir.depth + 1 });
        else warnings.push(`已达到目录深度上限：${name}`);
      } else if (entry.isFile()) {
        const stat = await lstat(join(root, name));
        const extension = extname(name).toLowerCase();
        const supported = extensions.has(extension) || documents.has(extension) || manifestNames.test(entry.name);
        const reason = !supported ? /\.(png|jpe?g|webp|bmp|tiff?)$/i.test(name) ? '此图片格式暂不支持 OCR，请转换为 PNG 或 JPEG'
          : extension === '.xls' ? '旧版 XLS 暂不支持，请另存为 XLSX' : '暂不支持此文件格式'
          : stat.size > (imageExtensions.has(extension) ? 32 * 1024 * 1024 : documents.has(extension) ? 10 * 1024 * 1024 : MAX_DOCUMENT_TEXT_BYTES) ? '文件超过读取大小上限' : '';
        index[name] = { type: 'file', bytes: stat.size, readable: !reason, ...(reason ? { reason } : {}) };
      }
    }
  }
  send('input.indexed', { root, entryCount: Object.keys(index).length, warnings, summary: '目录索引完成；文件正文将按需读取' });
  const sourceFiles = Object.keys(index).filter(p => index[p].readable && !prose.has(extname(p).toLowerCase()));
  const workspaceKind = sourceFiles.length ? 'source' : 'documents';
  return { project: true, workspaceKind, root, index, files: {}, warnings, inputHashes: {}, snapshotHash: hash(JSON.stringify(index)) };
}
const bounded = (n, fallback, max) => Math.max(1, Math.min(max, Math.floor(Number(n) || fallback)));
function localPath(value = '.') {
  if (typeof value !== 'string' || isAbsolute(value) || value.split(/[\\/]/).includes('..')) throw new Error('请使用工作区内的相对路径，不能使用 .. 或绝对路径');
  return value.replaceAll('\\', '/').replace(/^\.\//, '').replace(/\/$/, '') || '.';
}
function page(items, args, max = 100) {
  const offset = Math.max(0, Math.floor(Number(args.offset) || 0));
  const limit = bounded(args.limit, 40, max);
  const entries = items.slice(offset, offset + limit);
  return { entries, total: items.length, offset, hasMore: offset + limit < items.length, nextOffset: offset + limit < items.length ? offset + limit : null };
}
async function content(snapshot, path, signal, provider, onDelta) {
  let pending = pendingReads.get(snapshot);
  if (!pending) { pending = new Map(); pendingReads.set(snapshot, pending); }
  if (pending.has(path)) return pending.get(path);
  const operation = loadContent(snapshot, path, signal, provider, onDelta);
  pending.set(path, operation);
  try { return await operation; } finally { pending.delete(path); }
}
async function loadContent(snapshot, path, signal, provider, onDelta) {
  checkAbort(signal);
  if (snapshot.files[path]) return snapshot.files[path];
  if (!snapshot.index[path]?.readable) throw new Error(`文件未索引或不支持文本读取：${path}。请用 find_files 确认路径。`);
  const full = join(snapshot.root, path);
  const actual = await realpath(full);
  if (relative(snapshot.root, actual).startsWith('..') || isAbsolute(relative(snapshot.root, actual)) || actual !== full) throw new Error('路径已变化或含符号链接，请重新选择目录');
  if ((await ignoredPaths(snapshot.root, [path], signal)).has(path)) throw new Error('文件已被忽略，无法读取');
  const handle = await open(actual, 'r');
  let buffer;
  try {
    const extension = extname(path).toLowerCase();
    const limit = imageExtensions.has(extension) ? 32 * 1024 * 1024 : documents.has(extension) ? 10 * 1024 * 1024 : MAX_DOCUMENT_TEXT_BYTES;
    const bytes = Buffer.alloc(limit + 1);
    let length = 0;
    while (length < bytes.length) {
      checkAbort(signal);
      const count = await handle.read(bytes, length, bytes.length - length, length);
      if (!count.bytesRead) break;
      length += count.bytesRead;
    }
    if (length > limit) throw new Error('文件超过读取大小上限，请拆分后重试');
    buffer = bytes.subarray(0, length);
  } finally { await handle.close(); }
  checkAbort(signal);
  const digest = hash(buffer);
  const image = imageExtensions.has(extname(path).toLowerCase());
  const cached = image
    ? Object.values(snapshot.files).find(file => file.hash === digest && file.ocr) : null;
  let parsed;
  if (cached) {
    parsed = { content: cached.content, ocr: cached.ocr, partial: cached.partial, warnings: [] };
  } else {
    let extractions = snapshotExtractions.get(snapshot);
    if (!extractions) { extractions = new Map(); snapshotExtractions.set(snapshot, extractions); }
    const key = image ? `image:${digest}` : `${extname(path)}:${digest}`;
    let operation = extractions.get(key);
    if (!operation) {
      operation = parseDocument(buffer, extname(path).toLowerCase(), signal, provider, onDelta);
      extractions.set(key, operation);
    }
    try { parsed = await operation; }
    finally { if ((!image || signal?.aborted) && extractions.get(key) === operation) extractions.delete(key); }
  }
  const text = parsed.content;
  const total = Object.values(snapshot.files).reduce((sum, f) => sum + Buffer.byteLength(f.content), 0);
  if (total + Buffer.byteLength(text) > MAX_SNAPSHOT_TEXT_BYTES) throw new Error('本轮读取达到 16 MB 上限，请缩小搜索范围');
  if (parsed.ocr) {
    for (const warning of parsed.warnings) if (!snapshot.warnings.includes(warning)) snapshot.warnings.push(warning);
  } else snapshot.warnings.push(...parsed.warnings.map(w => `${path}：${w}`));
  snapshot.files[path] = { content: text, hash: digest, textHash: hash(text), lines: text.split(/\r?\n/).length,
    extracted: documents.has(extname(path).toLowerCase()), ...(parsed.ocr ? { ocr: parsed.ocr, partial: parsed.partial || false } : {}) };
  snapshot.inputHashes[path] = digest;
  snapshot.snapshotHash = hash(JSON.stringify(snapshot.inputHashes));
  return snapshot.files[path];
}
function cite(evidence, path, file, start, end) {
  let source = evidence.find((e) => e.path === path);
  if (!source) { source = { id: `E${evidence.length + 1}`, path, start, end, hash: file.hash, label: path, extracted: file.extracted,
    ...(file.ocr ? { ocr: file.ocr } : {}), ranges: [] }; evidence.push(source); }
  source.start = Math.min(source.start, start); source.end = Math.max(source.end, end);
  if (!source.ranges.some((range) => range.start === start && range.end === end)) source.ranges.push({ start, end });
  return source.id;
}
export function projectOverview(snapshot) {
  const paths = Object.keys(snapshot.index);
  const coverage = projectCoverage(snapshot);
  const summary = { ...coverage, excludedCount: coverage.excluded.length, unreadCount: coverage.unread.length,
    incompleteCount: coverage.incomplete.length, duplicateGroupCount: coverage.duplicates.length,
    excluded: coverage.excluded.slice(0, 30), unread: coverage.unread.slice(0, 30),
    incomplete: coverage.incomplete.slice(0, 30), duplicates: coverage.duplicates.slice(0, 30).map(group => group.slice(0, 30)),
    note: '路径示例最多各 30 项；完整清单保存在任务分析范围。' };
  return { entryCount: paths.length, workspaceKind: snapshot.workspaceKind, coverage: summary,
    rootEntries: page(paths.filter((p) => !p.includes('/')).map((path) => ({ path, ...snapshot.index[path] })), {}, 60),
    keyFiles: paths.filter((p) => snapshot.index[p].readable).sort((a, b) => sourcePriority(a) - sourcePriority(b) || a.localeCompare(b)).slice(0, 30),
    note: '目录清单不代表已读正文；sourceTexts 是本次提供的正文，其他文件需调用工具。覆盖范围见 coverage。' };
}

export function projectCoverage(snapshot) {
  const files = Object.entries(snapshot.index).filter(([, item]) => item.type === 'file');
  const evidence = snapshot.evidence || [];
  const unread = files.filter(([path, item]) => item.readable && !evidence.some(e => e.path === path));
  const excluded = files.filter(([, item]) => !item.readable).map(([path, item]) => ({ path, reason: item.reason || '不支持此格式' }));
  const incomplete = evidence.filter(e => {
    if (snapshot.files[e.path]?.partial) return true;
    const ranges = (e.ranges || [{ start: e.start, end: e.end }]).toSorted((a, b) => a.start - b.start);
    let end = 0;
    for (const range of ranges) { if (range.start > end + 1) return true; end = Math.max(end, range.end); }
    return end < (snapshot.files[e.path]?.lines || Infinity);
  }).map(e => e.path);
  const groups = new Map();
  const byExtension = {};
  for (const [path, item] of files) {
    const extension = extname(path).toLowerCase() || '(无扩展名)';
    byExtension[extension] ??= { total: 0, excluded: 0 };
    byExtension[extension].total++;
    if (!item.readable) byExtension[extension].excluded++;
  }
  for (const [path, file] of Object.entries(snapshot.files)) {
    if (!groups.has(file.hash)) groups.set(file.hash, []);
    groups.get(file.hash).push(path);
  }
  return contentCoverage({ total: files.length, byExtension, readable: files.filter(([, item]) => item.readable).length,
    parsed: Object.keys(snapshot.files).length, ocr: Object.values(snapshot.files).filter(file => file.ocr).length,
    provided: evidence.length, excluded, unread: unread.map(([path]) => path), incomplete,
    duplicates: [...groups.values()].filter(group => group.length > 1),
    partial: Boolean(excluded.length || unread.length || incomplete.length) });
}

export async function prepareDocuments(snapshot, signal, send = () => {}, provider) {
  if (snapshot.workspaceKind !== 'documents') return;
  let bytes = 0, count = 0, images = 0, imageBytes = 0;
  const entries = Object.entries(snapshot.index).sort(([first], [second]) =>
    Number(imageExtensions.has(extname(first).toLowerCase())) - Number(imageExtensions.has(extname(second).toLowerCase())));
  const selected = [];
  for (const [path, item] of entries) {
    if (!item.readable) continue;
    const image = imageExtensions.has(extname(path).toLowerCase());
    if (image) {
      if (images >= 100 || imageBytes + item.bytes > 256 * 1024 * 1024) continue;
      images++; imageBytes += item.bytes;
    } else {
      if (count >= 20 || bytes + item.bytes > 20 * 1024 * 1024) continue;
      count++; bytes += item.bytes;
    }
    selected.push([path, item]);
  }
  const progress = createOcrProgress(images, send);
  const originalPaths = Object.keys(snapshot.files);
  const pool = new Pool(provider?.pool?.limit ?? 1);
  const results = await Promise.allSettled(selected.map(([path, item]) => pool.use(async () => {
    const image = imageExtensions.has(extname(path).toLowerCase());
    const onOcrDelta = image ? progress.start(path) : undefined;
    send('input.file_started', { name: path, summary: image ? `正在识别图片文字（OCR）：${path}` : `正在解析：${path}` });
    try {
      const file = await content(snapshot, path, signal, provider, onOcrDelta);
      if (image) progress.finish(path, true);
      send('input.file_parsed', { name: path, lines: file.lines, ...(file.ocr ? { ocr: file.ocr } : {}),
        summary: `${file.ocr ? 'OCR 已识别' : '已解析'}：${path} · ${file.lines} 行` });
    } catch (error) {
      checkAbort(signal);
      if (image) progress.finish(path, false);
      item.readable = false; item.reason = error.message;
      snapshot.warnings.push(`${path} 未纳入分析：${error.message}`);
      send('input.file_rejected', { name: path, error: error.message });
    }
  }, signal)));
  checkAbort(signal);
  const rejected = results.find(result => result.status === 'rejected');
  if (rejected) throw rejected.reason;
  // Completion order must not change the initial evidence ordering.
  const paths = [...new Set([...originalPaths, ...selected.map(([path]) => path)])];
  snapshot.files = Object.fromEntries(paths.filter(path => snapshot.files[path]).map(path => [path, snapshot.files[path]]));
  snapshot.inputHashes = Object.fromEntries(Object.keys(snapshot.files).map(path => [path, snapshot.inputHashes[path]]));
  snapshot.snapshotHash = hash(JSON.stringify(snapshot.inputHashes));
}

export function documentFacts(snapshot) {
  const evidence = [];
  const files = [];
  let remaining = Object.values(snapshot.files).some(file => file.ocr) ? 12000 : 60000;
  for (const [path, file] of Object.entries(snapshot.files)) {
    if (!remaining || files.length >= 45) break;
    const lines = file.content.split('\n');
    const selected = [];
    let length = 0;
    for (const line of lines) {
      if (length + line.length + 1 > Math.min(12000, remaining)) break;
      selected.push(line); length += line.length + 1;
    }
    if (!selected.length) continue;
    remaining -= length;
    cite(evidence, path, file, 1, selected.length);
    files.push({ ...evidence.at(-1), excerpt: selected.join('\n') });
  }
  snapshot.evidence = evidence;
  const warnings = [...snapshot.warnings];
  if (Object.values(snapshot.files).some(file => file.ocr)) warnings.push('含图片 OCR 的初始正文合计最多 12000 字符；其他已解析文字需通过 read_file 按需读取，不代表已经通读。');
  return { evidence, files, warnings, sourceMode: 'directory' };
}
export async function projectTool(name, args, snapshot, evidence, signal, provider) {
  checkAbort(signal);
  if (!args || typeof args !== 'object' || Array.isArray(args)) throw new Error('工具参数须为对象');
  if (name === 'calculator') return calculate(args.expressions ?? args.expression);
  if (name === 'read_file') {
    const path = localPath(args.path ?? evidence.find((e) => e.id === args.evidenceId)?.path);
    const file = await content(snapshot, path, signal, provider);
    const lines = file.content.split(/\r?\n/);
    const start = bounded(args.startLine, 1, Math.max(1, lines.length + 1));
    if (start > lines.length) throw new Error(`起始行超出文件范围，共 ${lines.length} 行`);
    const count = bounded(args.lineCount, 100, 200);
    const selected = [];
    let chars = 0;
    for (const line of lines.slice(start - 1, start - 1 + count)) {
      if (chars + line.length > 16000 && selected.length) break;
      if (line.length > 16000) throw new Error('单行超过 16000 字符，请用 search_text 定位内容');
      selected.push(line); chars += line.length + 1;
    }
    const end = start + selected.length - 1;
    return { path, evidenceId: cite(evidence, path, file, start, end), startLine: start, endLine: end, totalLines: lines.length,
      ...(file.ocr ? { ocr: file.ocr, note: '图片 OCR 识别文字，金额、日期和表格列需对照原图核验' } : {}),
      text: selected.join('\n'), hasMore: end < lines.length, nextStartLine: end < lines.length ? end + 1 : null };
  }
  const dir = localPath(args.path ?? '.');
  if (dir !== '.' && snapshot.index[dir]?.type !== 'directory') throw new Error(`目录未索引：${dir}。请用 list_directory 确认路径。`);
  const prefix = dir === '.' ? '' : `${dir}/`;
  const paths = Object.keys(snapshot.index).filter((p) => p.startsWith(prefix));
  if (name === 'list_directory') return { path: dir, ...page(paths.filter((p) => !p.slice(prefix.length).includes('/')).sort().map((path) => ({ path, ...snapshot.index[path] })), args) };
  if (name === 'find_files') {
    const pattern = String(args.pattern || '*');
    if (pattern.length > 200) throw new Error('文件名模式过长');
    const regex = new RegExp(pattern.split('*').map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.*'), 'i');
    return { path: dir, pattern, ...page(paths.filter((p) => snapshot.index[p].type === 'file' && regex.test(p)).sort().map((path) => ({ path, ...snapshot.index[path] })), args) };
  }
  if (name === 'search_text') {
    if (typeof args.query !== 'string' || !args.query.trim() || args.query.length > 200) throw new Error('搜索词须为 1–200 个字符');
    const files = paths.filter((p) => snapshot.index[p].readable).sort();
    const offset = Math.max(0, Math.floor(Number(args.offset) || 0));
    const matches = []; const errors = [];
    let cursor = offset, scannedFiles = 0, bytes = 0;
    const limit = bounded(args.limit, 24, 50);
    for (; cursor < files.length && scannedFiles < 80 && bytes < 2 * 1024 * 1024; cursor++) {
      checkAbort(signal);
      const path = files[cursor];
      let file;
      try { file = await content(snapshot, path, signal, provider); } catch (error) { checkAbort(signal); errors.push({ path, error: error.message }); continue; }
      scannedFiles++; bytes += Buffer.byteLength(file.content);
      const hits = file.content.split(/\r?\n/).flatMap((text, i) => text.toLowerCase().includes(args.query.toLowerCase()) ? [{ line: i + 1, text: text.slice(0, 500) }] : []);
      const remaining = limit - matches.length;
      for (const hit of hits.slice(0, remaining)) matches.push({ path, evidenceId: cite(evidence, path, file, hit.line, hit.line), ...hit });
      if (matches.length >= limit) { cursor++; if (hits.length > remaining) errors.push({ path, error: '此文件匹配过多，请 read_file 查看完整上下文' }); break; }
    }
    return { path: dir, query: args.query, matches, scannedFiles, totalFiles: files.length, errors: errors.slice(0, 10), hasMore: cursor < files.length, nextOffset: cursor < files.length ? cursor : null,
      note: 'offset 按文件分页；匹配仅展示命中行片段，需 read_file 核对上下文。' };
  }
  throw new Error('未知工具。支持 list_directory、find_files、read_file、search_text、calculator');
}
