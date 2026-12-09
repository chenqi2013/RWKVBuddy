import { parse } from 'parse5';

const escape = text => String(text).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const containers = new Set(['main', 'div', 'section', 'article', 'header', 'footer', 'aside', 'nav']);
const forbidden = new Set(['script', 'style', 'template', 'iframe', 'svg', 'math', 'canvas', 'object', 'embed']);
const attrs = node => Object.fromEntries((node.attrs || []).map(a => [a.name, a.value]));
const bounded = (n, min, max) => Math.max(min, Math.min(max, n));
const length = (value, min = 0, max = 64) => {
  const match = /^(\d+(?:\.\d+)?)(px|rem)?$/.exec(value.trim());
  return match ? `${Math.round(bounded(Number(match[1]) * (match[2] === 'rem' ? 16 : 1), min, max) * 100) / 100}px` : '';
};
function color(value) {
  if (value.length > 300 || !/^[\w#%().,\s+-]+$/.test(value) || /url|var\s*\(|env\s*\(|expression|transparent/i.test(value)) return '';
  const functions = [...value.matchAll(/([a-z-]+)\s*\(/gi)].map(m => m[1].toLowerCase());
  return functions.every(f => ['rgb', 'rgba', 'hsl', 'hsla', 'linear-gradient', 'radial-gradient'].includes(f)) ? value : '';
}

// Accept visual decoration and normal-flow spacing, never clipping, overlays,
// CSS-generated text, text transforms or anything that can hide/reorder facts.
export function reportDecoration(style = '') {
  if (typeof style !== 'string' || style.length > 8000) return '';
  const rules = new Map();
  for (const declaration of style.split(';')) {
    const index = declaration.indexOf(':');
    if (index < 0) continue;
    const property = declaration.slice(0, index).trim().toLowerCase();
    let value = declaration.slice(index + 1).trim(), safe = '';
    if (/[!@<>{}\\]|\/\*/.test(value)) continue;
    if (['background', 'background-color'].includes(property)) safe = color(value);
    else if (/^(?:padding|margin)(?:-(?:top|right|bottom|left))?$/.test(property)) {
      const parts = value.split(/\s+/).map(v => length(v));
      if (parts.length <= 4 && parts.every(Boolean)) safe = parts.join(' ');
    } else if (['gap', 'row-gap', 'column-gap'].includes(property)) safe = length(value, 8, 48);
    else if (property === 'border-radius') safe = length(value, 0, 32);
    else if (property === 'max-width') safe = length(value, 360, 1440);
    else if (/^border(?:-(?:top|right|bottom|left))?$/.test(property)) {
      const match = /^(\d+(?:\.\d+)?)px\s+solid\s+(.+)$/.exec(value);
      if (match && color(match[2])) safe = `${bounded(Number(match[1]), 1, 4)}px solid ${match[2]}`;
    } else if (property === 'box-shadow') {
      if (value === 'none') safe = 'none';
      else if (/^[\w#%().,\s+-]+$/.test(value) && !/inset|url|var|expression/i.test(value)) safe = '0 16px 40px rgba(15,23,42,0.08)';
    }
    if (safe) rules.set(property, safe);
  }
  return [...rules].sort(([a], [b]) => a.localeCompare(b)).map(([p, v]) => `${p}:${v}`).join(';');
}

function nodeDecoration(style, slot = false) {
  return reportDecoration(style).split(';').filter(Boolean).flatMap(rule => {
    const [property, value] = rule.split(':');
    if (property === 'max-width') return [];
    if (/^(padding|margin)/.test(property)) {
      if (!slot) return []; // Nested model wrappers must not squeeze text away.
      return [`${property}:${value.split(' ').map(v => length(v, 0, property.startsWith('padding') ? 24 : 16)).join(' ')}`];
    }
    return [rule];
  }).join(';');
}

export function defaultReportLayout(report) {
  return { type: 'group', columns: 2, style: '', children: report.blocks.map((block, index) => ({
    type: 'slot', id: block.id, surface: index === 0 ? 'hero' : 'card', style: '',
  })) };
}

export function readReportLayout(report, html = '') {
  const document = parse(html), allowed = new Set(report.blocks.map(b => b.id));
  let body, stored;
  const find = node => {
    if (node.tagName === 'body') body = node;
    if (node.tagName === 'head') for (const child of node.childNodes || []) {
      const a = attrs(child);
      if (child.tagName === 'meta' && a.name === 'report-layout-plan' && a.content?.length <= 100000) {
        try { stored = JSON.parse(a.content); } catch { /* Incomplete streamed metadata. */ }
      }
    }
    for (const child of node.childNodes || []) find(child);
  };
  find(document);
  let count = 0;
  const normalize = (node, depth = 0) => {
    if (!node || ++count > 400 || depth > 12) return null;
    const style = nodeDecoration(node.style, node.type === 'slot');
    if (node.type === 'slot') return allowed.has(node.id) ? { type: 'slot', id: node.id,
      surface: ['hero', 'card', 'plain', 'accent'].includes(node.surface) ? node.surface : 'card', style } : null;
    if (node.type !== 'group' || !Array.isArray(node.children)) return null;
    const children = node.children.map(n => normalize(n, depth + 1)).filter(Boolean);
    return children.length ? { type: 'group', columns: [1, 2, 3].includes(node.columns) ? node.columns : 1, style, children } : null;
  };
  const fromDom = (node, depth = 0) => {
    if (!node || ++count > 400 || depth > 12 || forbidden.has(node.tagName)) return null;
    const a = attrs(node), style = nodeDecoration(a.style, Boolean(a['data-report-slot']));
    if (a['data-report-slot']) return allowed.has(a['data-report-slot']) ? { type: 'slot', id: a['data-report-slot'],
      surface: ['hero', 'card', 'plain', 'accent'].includes(a['data-surface']) ? a['data-surface'] : 'card', style } : null;
    if (!containers.has(node.tagName) && node.tagName !== 'body') return null;
    const children = (node.childNodes || []).map(n => fromDom(n, depth + 1)).filter(Boolean);
    // Grid columns are structural; never accept CSS order/row positioning.
    const repeat = /grid-template-columns\s*:\s*repeat\(\s*([123])\s*,/i.exec(a.style || '');
    const columns = Number(a['data-report-columns'] || repeat?.[1] || 1);
    return children.length ? { type: 'group', columns: [1, 2, 3].includes(columns) ? columns : 1, style, children } : null;
  };
  let layout = stored ? normalize(stored) : fromDom(body);
  const ids = [];
  const visit = node => { if (!node) return; if (node.type === 'slot') ids.push(node.id); else node.children.forEach(visit); };
  visit(layout);
  // A partial, duplicated or reordered plan falls back to a complete dashboard.
  // Preserve all original sections and their context, rather than patching gaps.
  if (JSON.stringify(ids) !== JSON.stringify(report.blocks.map(b => b.id))) layout = null;
  return layout || defaultReportLayout(report);
}

export function renderReportLayout(report, layout) {
  const blocks = new Map(report.blocks.map(block => [block.id, block]));
  const isWide = node => node.type === 'slot' ? ['lead', 'table'].includes(blocks.get(node.id).kind) : node.children.some(isWide);
  const render = node => {
    if (node.type === 'group') return `<div class="report-grid${isWide(node) ? ' group-wide' : ''}" data-columns="${node.columns}" style="${escape(node.style)}">${node.children.map(render).join('')}</div>`;
    const block = blocks.get(node.id);
    const wide = block.kind === 'lead' || block.kind === 'table';
    return `<section id="report-${block.id}" class="report-panel surface-${node.surface}${wide ? ' panel-wide' : ''}" data-source-block="${block.id}" style="${escape(node.style)}"><div class="report-copy${block.heading ? ' has-heading' : ''}">${block.html}</div></section>`;
  };
  return render(layout);
}

export function reportLayoutMeta(layout) { return `<meta name="report-layout-plan" content="${escape(JSON.stringify(layout))}">`; }
