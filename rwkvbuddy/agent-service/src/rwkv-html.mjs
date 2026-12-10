import { directRequest } from './rwkv-worker.mjs';
import { connection } from './connection.mjs';
import { GenerationMetrics } from './generation-metrics.mjs';
import { checkAbort } from './runtime.mjs';
import { createHash, randomUUID } from 'node:crypto';
import { mkdir, writeFile, rename } from 'node:fs/promises';
import { join } from 'node:path';

// Keep sampling independent from the report-layout prompt version.
export const HTML_TEMPLATE_REVISION = 'albatross-dashboard-v11';
export const DEFAULT_HTML_PAGE_COUNT = 1;
export function resolveHtmlPageCount(value) {
  return Number.isInteger(value) && value >= 1 && value <= 5 ? value : DEFAULT_HTML_PAGE_COUNT;
}
export const HTML_PREFIX = 'Write HTML:';
export const HTML_REPORT_INTRO = `根据下面已经完成的分析结果，制作一个完整、精美的中文分析报告网页：
`;
// Reuse the reference report's visual language, never its example business data.
// Keep full-document generation and the existing continuation format/sampling.
export const HTML_REPORT_GUIDELINES = `展示要求：
1. 经营、销售、财务类报告采用一致的蓝白分析看板：浅灰蓝背景（#f6f9fc）、白色圆角卡片、蓝色主色（#2563eb）、深色正文、适度阴影与留白。正文居中，最大宽度约1120px，窄屏自动单列。相似资料保持相同的栏目顺序和视觉风格，不每次随机换主题；其他主题按实际分析内容适配。
2. 栏目依次为：报告标题与分析期间、核心结论摘要、核心指标卡、时间趋势图、分类对比图、关键数据表、发现与建议、资料范围与局限。核心指标只选分析中已有的3–4项；不足时按实际数量。没有对应数据的栏目省略，不为凑布局补造产品、客户、区域或指标。
3. 趋势图是多期数据的首要展示方式：分析正文中存在至少两个同口径时间点及对应数值时，必须绘制真实的折线图或柱状图，按时间排序，标明系列名、时间、单位、图例和关键点数值；图下给出对应数据表。缺失点保留空缺，不补0、不插值；只有单期数据时明确“缺少同口径多期数据，无法展示趋势”，改用现有数据作分类对比，不编造历史曲线。
4. 区域、产品、客户等分类数据用横向条形图对比；只有分析已给出同一总体的完整占比数据时才用环形图。金额和百分比不用同一数值轴；不同客户、区域、期间与统计口径不得拼成一个时间序列，不能把单个客户金额标成区域总额。
5. 图表优先使用内联SVG，直接画出可见的折线、数据点或条形，带轴标签和数值；不只输出空容器或“图表展示”等说明文字。图表不依赖外网CDN，下载后离线也能查看；如用JavaScript增强交互，先提供可见图形和数据表，固定图表高度，脚本放在正文之后。
6. 分析正文是唯一事实来源，只调整排版，不重新分析、核算或改写数值与结论。保留单位、期间、来源标记、异常、口径冲突、建议及资料局限；正文与图表使用同一组原始数值。禁止模拟、演示、随机数据和虚构的涨跌、占比。正文没有提供的数据写“未提供”，不能根据标题猜测补齐。`;
// Albatross faster3a_2607/app4b.py HTML defaults. The local API implements
// Gradio occurrence penalties separately from Lightning alpha_*; never mix them.
export const HTML_SETTINGS = Object.freeze({ temperature: 1, top_k: 500, top_p: .5, max_tokens: 16000,
  presence_penalty: 1, count_penalty: .1, penalty_decay: .99, chunk_size: 1,
  stream: true, enable_think: false, pad_zero: true });
// Chat models need a separate coding profile: penalties on repeated HTML/CSS
// syntax caused placeholder loops, and default reasoning consumed most tokens.
export const CLOUD_HTML_SETTINGS = Object.freeze({ temperature: .2, top_p: .9, max_tokens: 16000,
  presence_penalty: 0, frequency_penalty: 0, enable_thinking: false,
  chat_template_kwargs: { enable_thinking: false }, reasoning_effort: 'none',
  stream: true, stream_options: { include_usage: true } });

export function htmlRequest(_question, answer, model, feedback = '') {
  if (typeof answer !== 'string' || !answer.trim()) throw new Error('分析尚未完成，不能生成网页');
  if (Buffer.byteLength(answer) > 120000) throw new Error('分析正文过长，请先生成精简报告后再制作网页');
  const data = JSON.stringify({ 分析正文: answer });
  // Preserve the existing continuation suffix; only the report instructions change.
  return { contents: [`User: ${HTML_PREFIX} ${HTML_REPORT_INTRO}${data}\n\n先输出body中的可见正文，较长的style和script放在正文之后，以便尽早显示网页。\n\n${HTML_REPORT_GUIDELINES}\n\nAssistant: <think></think`], ...HTML_SETTINGS, model };
}

export function webpageText(html) {
  return html.replace(/<(script|style|template|noscript)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi, '')
    .replace(/<!--(?:[\s\S]*?-->|[\s\S]*$)/g, '').replace(/<[^>]*(?:>|$)/g, ' ').replace(/\s+/g, ' ').trim();
}

function visibleHtml(content) {
  return content.replace(/<think>[\s\S]*?<\/think>/gi, '').replace(/<think>[\s\S]*$/gi, '');
}

// Catch generated filler, while leaving repeated table rows, CSS and SVG alone.
export function htmlOutputRepeats(content) {
  const tail = visibleHtml(content).slice(-5000);
  const placeholders = tail.match(/<!--\s*(?:CONTINUE(?: BELOW)?|(?:END OF )?PLACEHOLDER(?: SECTION)?|REAL CONTENT RESUMES HERE)\s*-->/gi) || [];
  if (placeholders.length >= 8) return true;
  const filler = tail.match(/<div\b[^>]*style\s*=\s*["'][^"']*display\s*:\s*none[^"']*["'][^>]*>\s*占位清理结束[。.]?\s*<\/div>/gi) || [];
  if (filler.length >= 5) return true;
  const text = tail.replace(/(?:<\/[^>]+>\s*)+$/g, '').split('>').at(-1).replace(/[，。！!？?\s]+$/g, '');
  for (let width = 2; width <= 20; width++) {
    const word = text.slice(-width), copies = Math.max(20, Math.ceil(160 / width));
    if (/^[\u4e00-\u9fff]+$/.test(word) && word.length === width && text.endsWith(word.repeat(copies))) return true;
  }
  return false;
}

// A missing doctype is harmless only when the rest is an explicitly closed
// document. Never append closing tags or turn a partial body into a deliverable.
function cloudDocument(content) {
  const source = visibleHtml(content);
  if (/<!doctype\s+html\s*>/i.test(source)) return source;
  if (!/^\s*(?:```(?:html)?\s*)?<html\b/i.test(source)) return source;
  const start = source.search(/<html\b/i);
  return start < 0 ? source : `<!DOCTYPE html>\n${source.slice(start)}`;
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
    if (!['chat', 'openai-chat'].includes(config.htmlTransport)) this.target.endpoint = `${this.target.baseUrl}/completions`;
  }
  async generate(question, answer, signal, onDelta = () => {}, feedback = '') {
    const template = htmlRequest(question, answer, this.config.model, feedback);
    const { contents, ...settings } = template;
    const body = this.config.htmlTransport === 'openai-chat'
      ? { ...CLOUD_HTML_SETTINGS, model: this.config.model, messages: [
          { role: 'system', content: '你是中文报告网页设计师。只输出一份完整HTML文档，首行为<!DOCTYPE html>，必须包含head、body并以</body></html>结束。不要Markdown代码围栏、前后说明、占位块、省略号示意、CONTINUE或“后续代码省略”。使用紧凑CSS和实际图表，一次写完所有正文与样式；保留分析中的数据、结论和局限。' },
          { role: 'user', content: contents[0].replace(/^User: /, '').replace(/\n\nAssistant: <think><\/think$/, '') +
            (feedback ? '\n\n上次网页未完整交付。重新生成更紧凑的完整页面：完整保留已给出的数据、结论和局限，减少装饰性代码和说明，不能续写上次的占位或重复片段。必须闭合body和html标签。' : '') },
        ] }
      : this.config.htmlTransport === 'chat' ? template : { ...settings, prompt: contents[0] };
    const controller = new AbortController();
    const requestSignal = AbortSignal.any([signal, controller.signal, AbortSignal.timeout(30 * 60 * 1000)]);
    let content = '', completed, done = false, finish = '', generation = {}, lastPublished = 0, lastPreview = 0, reasoningCharacters = 0, sawEvent = false;
    const started = Date.now();
    const timing = {};
    const metrics = new GenerationMetrics();
    const chat = this.config.htmlTransport === 'openai-chat';
    const diagnostics = () => ({ finishReason: finish || null, publicCharacters: content.length, reasoningCharacters,
      hasDoctype: /<!doctype\s+html\s*>/i.test(content), hasHtml: /<html\b/i.test(content),
      hasHead: /<head\b/i.test(content), hasBody: /<body\b/i.test(content),
      bodyClosed: /<\/body\s*>/i.test(content), htmlClosed: /<\/html\s*>/i.test(content) });
    const publishFailure = () => onDelta(content.length, visibleHtml(content).slice(-16000),
      { phase: 'failed', generation, timing: { ...timing }, diagnostics: diagnostics() });
    const fail = (message, code) => {
      publishFailure();
      throw Object.assign(new Error(message), { code, diagnostics: diagnostics() });
    };
    onDelta(0, '', { phase: 'requesting' });
    const consumeEvent = event => {
      sawEvent = true;
      if (event.error) throw new Error(event.error.message || 'RWKV 网页生成失败');
      for (const choice of event.choices || []) {
        if ((choice.index ?? 0) !== 0) throw new Error('网页生成只接受一个候选页面');
        content += choice.text ?? choice.delta?.content ?? choice.message?.content ?? '';
        reasoningCharacters += (choice.delta?.reasoning_content || choice.delta?.reasoning || choice.message?.reasoning_content || '').length;
        if (choice.finish_reason) finish = choice.finish_reason;
      }
      if (content && timing.firstOutputMs == null) timing.firstOutputMs = Date.now() - started;
      if (Buffer.byteLength(content) > 2 * 1024 * 1024) fail('网页输出超过 2 MB 上限', 'HTML_OUTPUT_TOO_LARGE');
      const count = event.rwkv?.generated_tokens;
      generation = metrics.update({ ...event, ...(Number.isSafeInteger(count) ? { usage: { ...event.usage, completion_tokens: count } } : {}) });
      if (chat && htmlOutputRepeats(content)) fail('网页模型出现连续重复或占位输出，未完成有效网页；分析答案已保留', 'HTML_REPETITION');
      const candidate = chat ? cloudDocument(content) : content;
      completed = extractHtml(candidate);
      const draft = htmlDraft(candidate);
      const bodyAt = /<body\b[^>]*>/i.exec(draft);
      const firstContent = timing.firstContentMs == null && bodyAt && webpageText(draft.slice(bodyAt.index + bodyAt[0].length));
      if (firstContent) Object.assign(timing, { firstContentMs: Date.now() - started,
        firstContentCharacters: content.length });
      if (completed || firstContent || !lastPreview && draft || Date.now() - lastPublished > 250) {
        const preview = completed || firstContent || !lastPreview || Date.now() - lastPreview > 300 ? draft : '';
        if (preview) lastPreview = Date.now();
        onDelta(content.length, visibleHtml(content).slice(-16000), { phase: 'streaming', generation, htmlCharacters: content.length, timing: { ...timing },
          ...(preview ? { previewHtml: preview } : {}) }); lastPublished = Date.now();
      }
      // Once a complete document is received, cancel only this HTTP request.
      if (completed) controller.abort();
    };
    const consume = line => {
      line = line.trimStart();
      if (!line.startsWith('data:')) return;
      const raw = line.slice(5).trim();
      if (raw === '[DONE]') { done = true; return; }
      consumeEvent(JSON.parse(raw));
    };
    let response;
    try { response = await this.request(this.target.endpoint, { body, headers: this.target.headers, signal: requestSignal,
      limit: chat ? 16 * 1024 * 1024 : 2 * 1024 * 1024, onLine: consume }); }
    catch (error) { checkAbort(signal); if (!completed || !controller.signal.aborted) {
      if (content) publishFailure();
      if (!error.diagnostics) error.diagnostics = diagnostics();
      throw error;
    } }
    checkAbort(signal);
    if (response && response.status !== 200) throw new Error(this.config.htmlTransport === 'openai-chat'
      ? `网页模型 HTTP ${response.status}；请检查 Chat Completions 地址、模型名称与 API Key`
      : `RWKV 网页 HTTP ${response.status}；请确认服务支持 /v1/completions、top_k 及 presence_penalty/count_penalty/penalty_decay 参数`);
    if (!completed && !done && response?.text && !sawEvent) {
      // Some gateways buffer a requested stream and return a regular JSON reply.
      const responseText = response.text.trimStart();
      if (responseText.startsWith('{')) consumeEvent(JSON.parse(responseText));
      else for (const line of responseText.split(/\r?\n/)) consume(line);
    }
    if (!completed) fail(finish === 'length'
      ? `网页生成达到 ${HTML_SETTINGS.max_tokens} token 上限，未收到完整 HTML；分析答案已保留`
      : finish === 'content_filter' ? '网页响应被服务端过滤，未交付完整内容；分析答案已保留'
      : '网页模型未提交完整 HTML（缺少文档结构或结束标签）；分析答案已保留',
      finish === 'length' ? 'HTML_OUTPUT_TRUNCATED' : finish === 'content_filter' ? 'HTML_CONTENT_FILTER' : 'HTML_INCOMPLETE');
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
