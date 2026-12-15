import { Marked, Renderer } from 'marked';
import { parse, parseFragment, serialize, serializeOuter } from 'parse5';
import { createHash } from 'node:crypto';
import { readReportLayout, renderReportLayout, reportLayoutMeta } from './report-layout.mjs';

const escape = text => String(text).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const markdown = new Marked({ gfm: true, breaks: true, renderer: {
  // Report text is data, including any embedded HTML or image references.
  html({ text }) { return escape(text); },
  table(token) { return `<div class="table-scroll">${Renderer.prototype.table.call(this, token)}</div>`; },
  image({ text, href }) { return `<span>${escape(text)} (${escape(href)})</span>`; },
  link({ tokens, href }) {
    const text = this.parser.parseInline(tokens);
    return /^(?:https?:\/\/|mailto:|#)/i.test(href)
      ? `<a href="${escape(href)}" rel="noreferrer">${text}</a>` : text;
  },
} });

export function prepareSourceReport(answer) {
  if (typeof answer !== 'string' || !answer.trim()) throw new Error('分析尚未完成，不能生成网页');
  if (Buffer.byteLength(answer) > 120000) throw new Error('分析正文过长，请先生成精简报告后再制作网页');
  const fragment = parseFragment(markdown.parse(answer)), blocks = [];
  const text = node => node.nodeName === '#text' ? node.value : (node.childNodes || []).map(text).join('');
  const hasTable = node => node.tagName === 'table' || (node.childNodes || []).some(hasTable);
  let current;
  for (const node of fragment.childNodes) {
    const label = text(node).trim();
    const heading = /^h[1-3]$/.test(node.tagName || '') || node.tagName === 'p' && label.length <= 28
      && !/[\n。；！？!?]/.test(label) && !/\d/.test(label);
    // Bound the design manifest, not the report: additional headings remain
    // intact in the final block instead of consuming the model's context.
    if (!current || heading && blocks.length < 48) {
      current = { id: `s${blocks.length}`, title: heading ? label.slice(0, 80) : blocks.length ? '报告正文' : '分析概览',
        kind: blocks.length ? 'section' : 'lead', heading, html: '' };
      blocks.push(current);
    }
    current.html += serializeOuter(node);
    if (current.kind !== 'lead' && hasTable(node)) current.kind = 'table';
  }
  const body = blocks.map(block => block.html).join('');
  return { body, blocks, sourceHash: createHash('sha256').update(answer).digest('hex'),
    shape: { language: 'zh-CN', hasTables: /^\s*\|.+\|\s*$/m.test(answer), length: answer.length > 8000 ? 'long' : 'standard',
      blocks: blocks.map(({ id, title, kind }) => ({ id, title, kind })) } };
}

const choices = {
  palette: ['blue', 'emerald', 'slate', 'amber', 'indigo', 'rose', 'cyan', 'violet'],
  layout: ['document', 'card'],
  spacing: ['comfortable', 'compact'],
  font: ['sans', 'serif'],
};
const defaults = { palette: 'blue', layout: 'card', spacing: 'comfortable', font: 'sans' };
function themeFromHtml(html) {
  const theme = { ...defaults };
  const visit = node => {
    if (node.tagName === 'head') for (const child of node.childNodes || []) {
      if (child.tagName !== 'meta') continue;
      const attrs = Object.fromEntries(child.attrs.map(a => [a.name, a.value]));
      for (const [key, values] of Object.entries(choices))
        if (attrs.name === `report-${key}` && values.includes(attrs.content)) theme[key] = attrs.content;
    }
    for (const child of node.childNodes || []) visit(child);
  };
  // Only four enumerated design choices can cross from model output to page.
  // Arbitrary CSS, body text, scripts and attributes are never reused.
  visit(parse(html || ''));
  return theme;
}

export function bindSourceReport(report, designHtml = '') {
  if (typeof report === 'string') report = prepareSourceReport(report);
  const theme = themeFromHtml(designHtml);
  const documentPage = report.kind === 'document';
  const title = documentPage ? escape(report.title) : '分析报告';
  const nav = documentPage ? report.blocks.filter(b => b.heading) : report.blocks;
  const layout = readReportLayout(report, designHtml);
  const accent = { blue: '#2457a7', emerald: '#17624b', slate: '#334155', amber: '#85550b', indigo: '#4f46a5', rose: '#a83263', cyan: '#126777', violet: '#713d9e' }[theme.palette];
  const font = theme.font === 'serif' ? 'Georgia,"Noto Serif SC","SimSun",serif' : 'system-ui,"Microsoft YaHei",sans-serif';
  const gap = theme.spacing === 'compact' ? '12px' : '22px';
  return `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="report-source-sha256" content="${report.sourceHash}">
${Object.entries(theme).map(([key, value]) => `<meta name="report-${key}" content="${value}">`).join('\n')}
${reportLayoutMeta(layout)}
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>${title}</title><style>
*{box-sizing:border-box}html{color-scheme:light;scroll-behavior:smooth}body{margin:0;background:radial-gradient(ellipse at 12% 0%,#e8edf6 0%,transparent 45%),#f4f6f9;color:#202938;font:15px/1.85 ${font}}
.report-shell{max-width:1360px;margin:auto;padding:42px 32px 64px}.report-masthead{display:flex;align-items:end;justify-content:space-between;gap:24px;padding:0 4px 26px;border-bottom:1px solid #dce2eb;margin-bottom:28px}.report-kicker{font-size:10px;letter-spacing:.28em;font-weight:700;color:${accent}}.report-title{font-size:32px;letter-spacing:-.04em;margin:4px 0 0;color:#15243b;line-height:1.3}.report-mark{width:46px;height:46px;flex:none;border:1px solid #d1dae8;border-radius:50%;background:radial-gradient(circle at 35% 30%,white,${accent});box-shadow:0 8px 24px #192f4c12}
.report-nav{display:flex;flex-wrap:wrap;gap:8px;margin:0 0 26px}.report-nav a{padding:6px 13px;border:1px solid #dce2eb;border-radius:100px;background:#ffffffc9;text-decoration:none;font-size:11px;color:#526178}.report-nav a:hover{border-color:${accent};color:${accent}}
.report-grid{display:grid;grid-template-columns:minmax(0,1fr);gap:22px;align-items:start;min-width:0;max-width:100%}.report-grid[data-columns="2"]{grid-template-columns:repeat(2,minmax(0,1fr))}.report-grid[data-columns="3"]{grid-template-columns:repeat(3,minmax(0,1fr))}.panel-wide,.group-wide{grid-column:1/-1}.report-panel{min-width:0;max-width:100%;border:1px solid #e0e5ed;border-radius:18px;background:white;box-shadow:0 8px 26px #152c4910;scroll-margin-top:24px;padding:6px}.surface-hero{padding:8px;background:linear-gradient(125deg,#162c4c,${accent});border-color:transparent}.surface-accent{border-top:4px solid ${accent}}.surface-plain{box-shadow:none;background:#f8fafc}.report-copy{border-radius:12px;background:#fff;color:#202938;padding:26px;min-width:0;font-size:15px;line-height:1.85}.surface-hero>.report-copy{padding:30px 34px;background:#fdfefe}.surface-hero>.report-copy>p:first-child{font-size:18px;line-height:1.9;color:#18314d;font-weight:500}.has-heading>p:first-child{font-size:17px;font-weight:700;color:${accent};padding-bottom:12px;border-bottom:1px solid #e4e9f0}
.report-copy h1,.report-copy h2,.report-copy h3,.report-copy h4,.report-copy h5,.report-copy h6{color:${accent};line-height:1.5;margin:1.4em 0 .65em}.report-copy h1:first-child,.report-copy h2:first-child,.report-copy h3:first-child{margin-top:0}.report-copy h1{font-size:26px}.report-copy h2{font-size:21px;letter-spacing:-.02em}.report-copy h3{font-size:17px}.report-copy p,.report-copy ul,.report-copy ol,.report-copy blockquote,.report-copy pre,.table-scroll{margin:0 0 ${gap}}.report-copy>:last-child{margin-bottom:0}.report-copy li{margin:8px 0}.report-copy a{color:${accent};overflow-wrap:anywhere}.report-copy blockquote{border-left:3px solid ${accent};padding:12px 18px;background:#f3f6fa;border-radius:0 8px 8px 0}
.table-scroll{overflow-x:auto;border:1px solid #dce3ee;border-radius:10px}table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums;font-size:13px}th,td{border-bottom:1px solid #e5eaf1;padding:13px 16px;text-align:left;vertical-align:top}th{background:#edf2f8;color:#24344c;font-size:12px;font-weight:700;white-space:nowrap}tbody tr:nth-child(even){background:#f7f9fc}tbody tr:last-child td{border-bottom:0}
.report-copy pre{overflow-x:auto;padding:16px;background:#f3f5f8;border-radius:8px}.report-copy code{font-family:Consolas,monospace}.report-copy p,.report-copy li,.report-copy td{overflow-wrap:anywhere}.report-copy hr{border:0;border-top:1px solid #dbe1e9;margin:24px 0}
@media(max-width:900px){.report-grid[data-columns]{grid-template-columns:minmax(0,1fr)}}@media(max-width:640px){.report-shell{padding:20px 12px 36px}.report-title{font-size:27px}.report-copy,.surface-hero>.report-copy{padding:20px}.report-grid{gap:14px}th,td{padding:10px;min-width:90px}}@media print{body{background:white}.report-shell{max-width:none;padding:0}.report-nav{display:none}.report-masthead{margin-bottom:18px}.report-grid[data-columns]{display:block}.report-panel{box-shadow:none;margin-bottom:18px;break-inside:avoid}.table-scroll{overflow:visible}}
${documentPage ? `
body{background:#f8f8f4;color:#192f32}.report-shell{max-width:1040px}.report-title{overflow-wrap:anywhere;letter-spacing:.02em}
.report-masthead{border-bottom:2px solid ${accent};margin-bottom:16px;padding-bottom:16px}.report-nav{margin-bottom:16px}.report-nav a{font-size:13px}
.report-grid[data-columns]{grid-template-columns:minmax(0,1fr);gap:16px}.report-panel{box-shadow:none;border-radius:12px}
.report-copy{padding:16px}.report-copy>:last-child{margin-bottom:0}.report-copy li{padding:4px 0 4px 6px}.report-copy ol>li::marker{color:${accent};font-weight:700}
.report-copy table{font-size:14px}.report-copy th{background:#f0f5f4}.report-copy td:first-child{min-width:8em}
@media(min-width:960px){.report-grid[data-columns="2"]:has(>.report-panel:not(.panel-wide)~.report-panel:not(.panel-wide)){grid-template-columns:repeat(2,minmax(0,1fr))}}
` : ''}
</style></head><body><main class="report-shell"><header class="report-masthead"><div><div class="report-kicker">${documentPage?'文档导读':'ANALYSIS REPORT'}</div><h1 class="report-title">${title}</h1></div>${documentPage?'':'<div class="report-mark" aria-hidden="true"></div>'}</header>${nav.length?`<nav class="report-nav" aria-label="章节">${nav.map(block => `<a href="#report-${block.id}">${escape(block.title)}</a>`).join('')}</nav>`:''}<article id="report-content">${renderReportLayout(report, layout)}</article></main></body></html>`;
}

// Compare the complete DOM against a locally rebuilt document. This detects
// changed cells, removed paragraphs, reordered scopes, injected scripts or CSS.
export function verifySourceReport(html, report) {
  if (typeof report === 'string') report = prepareSourceReport(report);
  if (serialize(parse(html)) !== serialize(parse(bindSourceReport(report, html))))
    throw new Error('网页原文一致性校验失败，未发布网页');
  return { valid: true, method: 'source-binding', sourceHash: report.sourceHash };
}
