import { spawn } from 'node:child_process';
import { mkdtemp, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Pool, checkAbort, abortError } from './runtime.mjs';

export const imageExtensions = new Set(['.png', '.jpg', '.jpeg', '.bmp', '.tif', '.tiff']);
const pool = new Pool(1);

export async function recognizeImage(bytes, extension, signal) {
  checkAbort(signal);
  if (process.platform !== 'win32') throw new Error('图片 OCR 当前需要 Windows 10/11；此平台请先将图片转换为文字');
  return pool.use(async () => {
    const directory = await mkdtemp(join(tmpdir(), 'buddy-ocr-'));
    try {
      const path = join(directory, `image${extension}`);
      await writeFile(path, bytes);
      checkAbort(signal);
      const result = await new Promise((resolve, reject) => {
        const child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
          '-File', fileURLToPath(new URL('./windows-ocr.ps1', import.meta.url)), '-ImagePath', path], { windowsHide: true });
        const chunks = [];
        let size = 0, failure;
        const stop = error => { failure ??= error; child.kill(); };
        const cancel = () => stop(abortError());
        const timer = setTimeout(() => stop(new Error('图片 OCR 超过 60 秒，请裁剪或缩小图片后重试')), 60000);
        signal?.addEventListener('abort', cancel, { once: true });
        if (signal?.aborted) cancel();
        child.stdout.on('data', chunk => {
          size += chunk.length;
          if (size > 2 * 1024 * 1024) stop(new Error('图片 OCR 输出超过大小上限'));
          else chunks.push(chunk);
        });
        child.stderr.resume();
        child.once('error', error => { failure = new Error(`无法启动 Windows OCR：${error.message}`); });
        child.once('close', () => {
          clearTimeout(timer); signal?.removeEventListener('abort', cancel);
          if (failure) { reject(failure); return; }
          try {
            const parsed = JSON.parse(Buffer.concat(chunks).toString('utf8').replace(/^\uFEFF/, ''));
            if (parsed.error) throw new Error(parsed.error.includes('OCR_LANGUAGE_MISSING')
              ? '系统缺少 OCR 识别语言，请在 Windows 设置中安装简体中文或英文语言包的光学字符识别组件' : parsed.error);
            resolve(parsed);
          } catch (error) { reject(new Error(`图片 OCR 失败：${error.message}`)); }
        });
      });
      checkAbort(signal);
      if (!result.content?.trim()) throw new Error('图片 OCR 未识别到文字，请检查清晰度、方向及系统识别语言');
      return { content: result.content, partial: result.pages > 1, ocr: { engine: 'Windows.Media.Ocr', language: result.language,
        width: result.width, height: result.height },
      warnings: ['OCR 文字可能错字、漏字或打乱表格列；金额、税号、日期和小数点需对照原图核验，不能据此验证发票真实性。',
        ...(result.scaled ? ['图片已缩小至最长边 4000 像素识别，细小文字可能遗漏。'] : []),
        ...(result.pages > 1 ? ['多页图片仅识别第一帧，其余页面未分析。'] : [])] };
    } finally { await rm(directory, { recursive: true, force: true }); }
  }, signal);
}
