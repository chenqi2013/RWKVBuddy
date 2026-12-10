import { directRequest } from './rwkv-worker.mjs';
import { connection } from './connection.mjs';
import { GenerationMetrics } from './generation-metrics.mjs';
import { checkAbort } from './runtime.mjs';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, writeFile, rename } from 'node:fs/promises';
import { join } from 'node:path';

// Keep sampling independent from the report-layout prompt version.
export const HTML_TEMPLATE_REVISION = 'albatross-live-v9';
export const DEFAULT_HTML_PAGE_COUNT = 1;
export function resolveHtmlPageCount(value) {
  return Number.isInteger(value) && value >= 1 && value <= 5 ? value : DEFAULT_HTML_PAGE_COUNT;
}
export const HTML_PREFIX = 'Write HTML:';
export const HTML_REPORT_INTRO = `根据下面已经完成的分析结果，制作一个完整、精美的中文分析报告网页：
`;
// Albatross faster3a_2607/app4b.py HTML defaults. The local API implements
// Gradio occurrence penalties separately from Lightning alpha_*; never mix them.
export const HTML_SETTINGS = Object.freeze({ temperature: 1, top_k: 500, top_p: .5, max_tokens: 16000,
  presence_penalty: 1, count_penalty: .1, penalty_decay: .99, chunk_size: 1,
  stream: true, enable_think: false, pad_zero: true });

export function htmlRequest(_question, answer, model, feedback = '') {
  if (typeof answer !== 'string' || !answer.trim()) throw new Error('分析尚未完成，不能生成网页');
  if (Buffer.byteLength(answer) > 120000) throw new Error('分析正文过长，请先生成精简报告后再制作网页');
  const data = JSON.stringify({ 分析正文: answer });
  // Preserve the existing continuation suffix; only the report instructions change.
  return { contents: [`User: ${HTML_PREFIX} ${HTML_REPORT_INTRO}${data}\n\n先输出body中的可见正文，较长的style和script放在正文之后，以便尽早显示网页。\n\nAssistant: <think></think`], ...HTML_SETTINGS, model };
}

export function webpageText(html) {
  return html.replace(/<(script|style|template|noscript)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi, '')
    .replace(/<!--(?:[\s\S]*?-->|[\s\S]*$)/g, '').replace(/<[^>]*(?:>|$)/g, ' ').replace(/\s+/g, ' ').trim();
}

function visibleHtml(content) {
  return content.replace(/<think>[\s\S]*?<\/think>/gi, '').replace(/<think>[\s\S]*$/gi, '');
}

export function extractHtml(content) {
  content = visibleHtml(content);
  // Ignore structural-looking strings inside scripts, styles and comments.
  const structure = content.replace(/<!--(?:[\s\S]*?-->|[\s\S]*$)|<(script|style)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi,
    part => part.replace(/[^\r\n]/g, ' '));
  const start = structure.search(/<!doctype\s+html\s*>/i);
  if (start < 0) return null;
  const end = /<\/html\s*>/ig; end.lastIndex = start;
  const match = end.exec(structure);
  if (!match) return null;
  const html = content.slice(start, match.index + match[0].length);
  const document = structure.slice(start, match.index + match[0].length);
  if (!/<html\b/i.test(document) || !/<head\b/i.test(document) || !/<body\b/i.test(document) || !/<\/body\s*>/i.test(document)) return null;
  return html;
}

export function htmlDraft(content) {
  content = visibleHtml(content);
  const start = content.search(/<!doctype\s+html\s*>/i);
  if (start < 0 || !/<body\b[^>]*>/i.test(content.slice(start))) return '';
  return content.slice(start);
}

export class RwkvHtml {
  constructor(config, { request = directRequest } = {}) {
    this.config = config; this.target = connection({ ...config, protocol: 'chat' }); this.request = request;
    if (config.htmlTransport !== 'chat') this.target.endpoint = `${this.target.baseUrl}/completions`;
  }
  async generate(question, answer, signal, onDelta = () => {}, feedback = '') {
    const template = htmlRequest(question, answer, this.config.model, feedback);
    const { contents, ...settings } = template;
    const body = this.config.htmlTransport === 'chat' ? template : { ...settings, prompt: contents[0] };
    const controller = new AbortController();
    const requestSignal = AbortSignal.any([signal, controller.signal, AbortSignal.timeout(30 * 60 * 1000)]);
    let content = '', completed, done = false, finish = '', generation = {}, lastPublished = 0, lastPreview = 0;
    const started = Date.now();
    const timing = {};
    const metrics = new GenerationMetrics();
    onDelta(0, '', { phase: 'requesting' });
    const consume = line => {
      if (!line.startsWith('data:')) return;
      const raw = line.slice(5).trim();
      if (raw === '[DONE]') { done = true; return; }
      const event = JSON.parse(raw);
      if (event.error) throw new Error(event.error.message || 'RWKV 网页生成失败');
      for (const choice of event.choices || []) {
        if ((choice.index ?? 0) !== 0) throw new Error('网页生成只接受一个候选页面');
        content += choice.text ?? choice.delta?.content ?? choice.message?.content ?? '';
        if (choice.finish_reason) finish = choice.finish_reason;
      }
      if (content && timing.firstOutputMs == null) timing.firstOutputMs = Date.now() - started;
      if (Buffer.byteLength(content) > 2 * 1024 * 1024) throw new Error('网页输出超过 2 MB 上限');
      const count = event.rwkv?.generated_tokens;
      generation = metrics.update({ ...event, ...(Number.isSafeInteger(count) ? { usage: { ...event.usage, completion_tokens: count } } : {}) });
      completed = extractHtml(content);
      const draft = htmlDraft(content);
      const bodyAt = /<body\b[^>]*>/i.exec(draft);
      const firstContent = timing.firstContentMs == null && bodyAt && webpageText(draft.slice(bodyAt.index + bodyAt[0].length));
      if (firstContent) Object.assign(timing, { firstContentMs: Date.now() - started,
        firstContentCharacters: content.length });
      if (completed || firstContent || !lastPreview && draft || Date.now() - lastPublished > 250) {
        const preview = completed || firstContent || !lastPreview || Date.now() - lastPreview > 300 ? draft : '';
        if (preview) lastPreview = Date.now();
        onDelta(content.length, draft.slice(-8000), { phase: 'streaming', generation, htmlCharacters: content.length, timing: { ...timing },
          ...(preview ? { previewHtml: preview } : {}) }); lastPublished = Date.now();
      }
      // Once a complete document is received, cancel only this HTTP request.
      if (completed) controller.abort();
    };
    let response;
    try { response = await this.request(this.target.endpoint, { body, headers: this.target.headers, signal: requestSignal, onLine: consume }); }
    catch (error) { checkAbort(signal); if (!completed || !controller.signal.aborted) throw error; }
    checkAbort(signal);
    if (response && response.status !== 200) throw new Error(`RWKV 网页 HTTP ${response.status}；请确认服务支持 /v1/completions、top_k 及 presence_penalty/count_penalty/penalty_decay 参数`);
    if (!completed && !done && response?.text) for (const line of response.text.split(/\r?\n/)) consume(line);
    if (!completed) throw new Error(finish === 'length' ? `网页生成达到 ${HTML_SETTINGS.max_tokens} token 上限，未收到完整 HTML；分析答案已保留` : 'RWKV 未提交完整 HTML；分析答案已保留');
    const html = completed;
    onDelta(content.length, '', { phase: 'completed', previewHtml: html, generation, timing: { ...timing }, metricsFinal: true });
    return { html, generation, timing: { ...timing } };
  }
}

export async function saveHtmlPage(html, directory, signal, variant = 0) {
  checkAbort(signal);
  if (!extractHtml(html)) throw new Error('网页不完整，未发布成果');
  const outputs = join(directory, 'outputs'); await mkdir(outputs, { recursive: true });
  const name = `分析网页-${variant ? variant + '-' : ''}${randomUUID().slice(0, 8)}.html`;
  const target = join(outputs, name), temporary = target + '.tmp';
  await writeFile(temporary, html, { flag: 'wx' }); checkAbort(signal); await rename(temporary, target);
  return { id: randomUUID(), name, format: 'html', bytes: Buffer.byteLength(html), hash: createHash('sha256').update(html).digest('hex'), path: target, producer: 'rwkv-html' };
}
