import {readTextPage,addTextRange} from './source-context.mjs';

export function calculate(expression) {
  if (typeof expression === 'string' && expression.length > 500) throw new Error('表达式过长');
  const expressions = Array.isArray(expression) ? expression
    : typeof expression === 'string' && /[,，]/.test(expression) ? expression.split(/[,，]/) : null;
  if (!expressions) return calculateOne(expression);
  if (!expressions.length || expressions.length > 20) throw new Error('批量计算需要 1–20 个算式');
  return { results: expressions.map(calculateOne), note: '各算式独立计算，不自动求和。普通浮点计算，不替代财务整数核算。' };
}
function calculateOne(expression) {
  if (typeof expression !== 'string' || expression.length > 500) throw new Error('表达式过长');
  const tokens = expression.match(/\d+(?:\.\d+)?|[()+*/%-]/g) || [];
  if (tokens.join('') !== expression.replace(/\s/g, '') || tokens.length > 100) throw new Error('仅支持数字、括号和 + - * / %');
  let position = 0;
  const atom = () => {
    const token = tokens[position++];
    if (token === '+' || token === '-') return (token === '-' ? -1 : 1) * atom();
    if (token === '(') { const result = sum(); if (tokens[position++] !== ')') throw new Error('括号不匹配'); return result; }
    if (!token || !/^\d/.test(token)) throw new Error('表达式无效');
    return Number(token);
  };
  const percent = () => {
    const result = atom();
    // A trailing percent is a financial percentage. Keep binary remainder,
    // including a signed right operand, compatible with existing expressions.
    if (tokens[position] === '%' && (position + 1 === tokens.length || tokens[position + 1] === ')')) {
      position++;
      return result / 100;
    }
    return result;
  };
  const product = () => {
    let result = percent();
    while (['*', '/', '%'].includes(tokens[position])) {
      const operator = tokens[position++]; const value = percent();
      result = operator === '*' ? result * value : operator === '/' ? result / value : result % value;
    }
    return result;
  };
  const sum = () => {
    let result = product();
    while (['+', '-'].includes(tokens[position])) { const operator = tokens[position++]; const value = product(); result = operator === '+' ? result + value : result - value; }
    return result;
  };
  const result = sum();
  if (position !== tokens.length || !Number.isFinite(result)) throw new Error('表达式无效或计算结果溢出');
  return { expression, result, note: '普通浮点计算，不替代财务整数核算。' };
}
export function analysisTool(name, args, snapshot, evidence,options={}) {
  if (!args || typeof args !== 'object' || Array.isArray(args)) throw new Error('工具参数须为对象');
  if (name === 'calculator') return calculate(args.expressions ?? args.expression);
  if (name === 'read_file') {
    const source = evidence.find((item) => item.id === args.evidenceId);
    if (!source || !snapshot.files[source.path]) throw new Error('证据 ID 不存在');
    const file=snapshot.files[source.path],page=readTextPage(file.content,args,options.maxTokens);
    source.start=Math.min(source.start||page.startLine,page.startLine);source.end=Math.max(source.end||0,page.endLine);
    source.ranges??=[];source.ranges.push({start:page.startLine,end:page.endLine});addTextRange(source,page);
    return { evidenceId:source.id,path:source.path,...page,...(file.workbook?{workbook:file.workbook}:{}) };
  }
  if (name === 'search_text') {
    if (typeof args.query !== 'string' || !args.query.trim() || args.query.length > 200) throw new Error('搜索词须为 1–200 个字符');
    const matches = [];
    for (const source of evidence) {
      const content = snapshot.files[source.path]?.content;
      if (!content) continue;
      for (const [index, line] of content.split(/\r?\n/).entries()) {
        if (line.toLowerCase().includes(args.query.toLowerCase())) matches.push({ evidenceId: source.id, path: source.path, line: index + 1, text: line.slice(0, 500) });
        if (matches.length >= 24) return { matches, limited: true };
      }
    }
    return { matches, limited: false };
  }
  throw new Error('工具不可用：仅支持资料内读取、文字检索和计算，不提供联网搜索或命令执行');
}
