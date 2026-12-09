import { parse, parseFragment, serialize } from 'parse5';

const normalize = text => text.replace(/[*`]/g, '').replace(/\s+/g, ' ').trim();
const escape = text => text.replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));

export function htmlReviewIssues(review, fallback = '核对响应无效') {
  if (!Array.isArray(review?.issues) || !review.issues.length) return fallback;
  return review.issues.slice(0, 3).map(issue => typeof issue === 'string' ? issue
    : issue?.issue || issue?.message || issue?.text || JSON.stringify(issue)).join('；');
}

export function htmlReviewDocument(html) {
  const document = parse(html), nodes = new Map();
  const visit = node => {
    if (['script', 'style', 'template', 'noscript'].includes(node.tagName)) return;
    if (node.nodeName === '#text' && node.value.trim()) nodes.set(`t${nodes.size}`, node);
    for (const child of node.childNodes || []) visit(child);
  };
  visit(document);
  // Preserve cell boundaries so the reviewer can distinguish a customer row
  // from regional totals instead of guessing scopes from a flat text stream.
  const ids = new Map([...nodes].map(([id, node]) => [node, id]));
  const tables = [];
  const collect = node => {
    if (['script', 'style', 'template', 'noscript'].includes(node.tagName)) return;
    if (node.tagName === 'table') {
      const rows = [];
      const findRows = part => {
        if (part !== node && part.tagName === 'table') return;
        if (part.tagName === 'tr') {
          const cells = (part.childNodes || []).filter(child => ['td', 'th'].includes(child.tagName)).map(cell => {
            const textIds = [];
            const findText = item => { if (ids.has(item)) textIds.push(ids.get(item)); for (const child of item.childNodes || []) findText(child); };
            findText(cell);
            return { header: cell.tagName === 'th', textIds };
          });
          rows.push(cells);
        } else for (const child of part.childNodes || []) findRows(child);
      };
      findRows(node);
      tables.push({ rows });
    }
    for (const child of node.childNodes || []) collect(child);
  };
  collect(document);
  return { document, nodes, text: [...nodes].map(([id, node]) => ({ id, text: node.value.trim() })), tables };
}

// The reviewing model can only select exact text from the authoritative answer,
// or remove an ungrounded text node. It cannot write HTML, JS, CSS or new facts.
export function correctHtmlText(page, review, answer) {
  const edits = review.edits || [], notes = review.notes || [];
  if (!Array.isArray(edits) || !Array.isArray(notes) || edits.length > 24 || notes.length > 6 || !edits.length && !notes.length)
    throw new Error('网页核对未提供可安全应用的文字修正');
  const source = normalize(answer), seen = new Set();
  const grounded = text => typeof text === 'string' && text.length <= 2000 && (!text || source.includes(normalize(text)));
  const safeEdits = [];
  for (const edit of edits) {
    // One synthesized phrase must not prevent another independently grounded
    // correction. Unsupported edits are never applied; the whole page is
    // reviewed again by the caller before publication.
    if (!edit || !page.nodes.has(edit.id) || seen.has(edit.id) || !grounded(edit.text)) continue;
    seen.add(edit.id);
    safeEdits.push(edit);
  }
  const visible = normalize([...page.nodes.values()].map(node => node.value).join(' '));
  const noteKeys = new Set();
  const safeNotes = notes.filter(note => {
    if (typeof note !== 'string' || !note.trim() || !grounded(note)) return false;
    const key = normalize(note);
    if (visible.includes(key) || noteKeys.has(key)) return false;
    noteKeys.add(key);
    return true;
  });
  if (!safeEdits.length && !safeNotes.length) throw new Error('网页修正超出原分析正文或没有可安全应用的修正');
  for (const edit of safeEdits) page.nodes.get(edit.id).value = edit.text;
  if (safeNotes.length) {
    const findBody = node => node.tagName === 'body' ? node : (node.childNodes || []).map(findBody).find(Boolean);
    const body = findBody(page.document);
    const fragment = parseFragment('<section class="mx-auto max-w-6xl p-6" style="padding:24px;max-width:1152px;margin:auto"><h2>分析范围与说明</h2>' +
      safeNotes.map(note => `<p>${escape(note)}</p>`).join('') + '</section>');
    for (const child of fragment.childNodes) { child.parentNode = body; body.childNodes.push(child); }
  }
  return serialize(page.document);
}
