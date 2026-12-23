import { createRequire } from 'node:module';
import { parentPort, workerData } from 'node:worker_threads';
import { unzipSync } from 'fflate';
import { XMLParser, XMLValidator } from 'fast-xml-parser';
import { documentTextLimit } from './document-limits.mjs';

const limit = documentTextLimit(workerData.extension);
const array = (value) => value == null ? [] : Array.isArray(value) ? value : [value];
const text = (value) => value == null ? '' : typeof value === 'object'
  ? Object.entries(value).filter(([key]) => !key.startsWith('@_')).map(([, item]) => array(item).map(text).join('')).join('')
  : String(value);
function xml(source, ordered = false) {
  if (/<!DOCTYPE|<!ENTITY/i.test(source)) throw new Error('文档包含不支持的 XML 声明');
  if (XMLValidator.validate(source) !== true) throw new Error('文档 XML 已损坏，请重新保存后重试');
  return new XMLParser({ ignoreAttributes: false, removeNSPrefix: true, parseTagValue: false,
    trimValues: false, preserveOrder: ordered }).parse(source);
}
function office(bytes) {
  let expanded = 0;
  return unzipSync(bytes, { filter: (file) => {
    if (!/^(ppt\/slides\/slide\d+\.xml|word\/document\.xml|xl\/(workbook\.xml|_rels\/workbook\.xml\.rels|sharedStrings\.xml|worksheets\/sheet\d+\.xml))$/.test(file.name)) return false;
    expanded += file.originalSize;
    if (file.originalSize > 16 * 1024 * 1024 || expanded > 32 * 1024 * 1024) throw new Error('文档解压后超过读取上限');
    return true;
  } });
}
const decode = (bytes) => new TextDecoder('utf-8', { fatal: true }).decode(bytes);
function pptx(bytes) {
  const files = office(bytes);
  const slides = Object.keys(files).filter(k=>k.startsWith('ppt/slides/')).sort((a,b)=>a.localeCompare(b,'en',{numeric:true}));
  if(!slides.length) throw new Error('演示文稿中没有幻灯片');
  const pages=slides.map((k,i)=>{
    const parts=[];
    function walk(nodes) {
      for (const node of array(nodes)) for (const [key,value] of Object.entries(node)) {
        if(key==='t') parts.push(text(value));
        else if(Array.isArray(value)) walk(value);
      }
    }
    walk(xml(decode(files[k]),true));
    return parts.join('').trim() ? '幻灯片 '+(i+1)+'\n'+parts.join('\n') : '';
  });
  return {content:pages.join('\n'),warnings:['仅提取幻灯片文字，图片与备注未纳入。']};
}
function docx(bytes) {
  const files = office(bytes);
  if (!files['word/document.xml']) throw new Error('不是有效的 DOCX 文档');
  function walk(nodes) {
    return array(nodes).map((node) => Object.entries(node).map(([key, value]) => {
      if (key === '#text') return String(value);
      if (key === 'tab') return '\t';
      if (key === 'br' || key === 'cr') return '\n';
      if (key.startsWith(':') || key === 'instrText' || key === 'del') return '';
      return walk(value) + (key === 'p' || key === 'tr' ? '\n' : key === 'tc' ? '\t' : '');
    }).join('')).join('');
  }
  return { content: walk(xml(decode(files['word/document.xml']), true)), warnings: ['DOCX 已提取正文和表格文字；图片、批注、页眉页脚未纳入。'] };
}
function xlsx(bytes) {
  const files = office(bytes);
  const read = (name) => files[name] ? xml(decode(files[name])) : null;
  const workbook = read('xl/workbook.xml');
  if (!workbook?.workbook) throw new Error('不是有效的 XLSX 工作簿');
  const strings = array(read('xl/sharedStrings.xml')?.sst?.si).map(text);
  const relationships = array(read('xl/_rels/workbook.xml.rels')?.Relationships?.Relationship);
  const output = workbookText('XLSX');
  for (const sheet of array(workbook.workbook.sheets?.sheet)) {
    const rel = relationships.find((item) => item['@_Id'] === sheet['@_id']);
    const target = rel?.['@_Target']?.replace(/^\//, '');
    const path = target?.startsWith('xl/') ? target : `xl/${target}`;
    const data = read(path);
    if (!data?.worksheet) throw new Error(`无法读取工作表 ${sheet['@_name'] || ''}`);
    output.sheet(sheet['@_name'] || path, sheet['@_state'] || 'visible');
    for (const row of array(data.worksheet.sheetData?.row)) {
      for (const cell of array(row.c)) {
        const value = cell['@_t'] === 's' ? strings[Number(text(cell.v))] ?? ''
          : cell['@_t'] === 'inlineStr' ? text(cell.is) : text(cell.v);
        output.cell(cell['@_r'] || '?', value, cell.f ? text(cell.f) : null);
      }
      output.endRow();
    }
  }
  return output.finish();
}

// Use the same sparse cell addresses, sheet boundaries and budgets for both formats.
function workbookText(format) {
  const lines = [], sheets = [];
  let current, values = [], cells = 0, size = 0, lineNumber = 0;
  function count(value) {
    size += Buffer.byteLength(value, 'utf8') + 1;
    if (size > limit) throw new Error('工作簿提取文本超过 8 MB，请拆分后重试');
  }
  function sheet(name, state) {
    const heading = `[工作表：${name}]`;
    count(heading);
    lines.push(heading);
    lineNumber++;
    current = {name, state, rows:0, cells:0, startLine:lineNumber, endLine:lineNumber};
    sheets.push(current);
  }
  function cell(address, value, formula) {
    if (value === '' && formula == null) return;
    if (++cells > 50000) throw new Error('工作簿超过 50000 个有内容的单元格，请拆分后重试');
    const result = `${address}=${formula != null ? `=${formula} [缓存值：${value || '无'}]` : value}`;
    count(result);
    values.push(result);
    current.cells++;
  }
  function endRow() {
    if (!values.length) return;
    const row = values.join('\t');
    lines.push(row);
    current.rows++;
    lineNumber += 1 + (row.match(/\n/g)?.length || 0);
    current.endLine = lineNumber;
    values = [];
  }
  function finish() {
    if (!cells) throw new Error('工作簿没有可读取的单元格');
    return { content:lines.join('\n'), workbook:{sheetCount:sheets.length,sheets},
      warnings:[`${format} 已提取工作表单元格；公式仅显示公式及文件内缓存值，未重算，日期可能显示为原始序列值。图表、图片未纳入。`] };
  }
  return {sheet,cell,endRow,finish};
}

function legacyXls(bytes) {
  // Restrict the reader to Excel compound files. SheetJS would otherwise
  // accept arbitrary text (including an HTML error page) as a spreadsheet.
  const buffer = Buffer.from(bytes);
  if (buffer.subarray(0, 8).toString('hex') !== 'd0cf11e0a1b11ae1')
    throw new Error('不是有效的旧版 XLS 工作簿，请检查文件格式或另存为 XLSX');
  // CommonJS includes the legacy character tables for older BIFF files.
  const XLS = createRequire(import.meta.url)('xlsx');
  let book;
  try {
    book = XLS.read(buffer, {type:'buffer', cellFormula:true, cellNF:true, cellHTML:false, bookVBA:false});
    if (!book.SheetNames.length) throw new Error('empty workbook');
  } catch (error) {
    if (/password|encrypt/i.test(error.message)) throw new Error('旧版 XLS 已加密，请先解密后重试');
    throw new Error('旧版 XLS 解析失败，请检查文件是否损坏或另存为 XLSX');
  }
  const output = workbookText('XLS');
  for (const [index, name] of book.SheetNames.entries()) {
    const sheet = book.Sheets[name];
    if (!sheet) throw new Error(`旧版 XLS 无法读取工作表 ${name}`);
    const hidden = book.Workbook?.Sheets?.[index]?.Hidden;
    output.sheet(name, ['visible','hidden','veryHidden'][hidden] || 'visible');
    // Never walk an inflated !ref range for a sparse sheet.
    const entries = [];
    for (const key of Object.keys(sheet)) {
      if (!/^[A-Z]+[1-9]\d*$/.test(key)) continue;
      const cell = sheet[key];
      if (cell.t === 'z' || ((cell.v == null || cell.v === '') && !cell.f)) continue;
      if (entries.length >= 50000) throw new Error('工作簿超过 50000 个有内容的单元格，请拆分后重试');
      entries.push({key, ...XLS.utils.decode_cell(key)});
    }
    let previous;
    for (const {key,r} of entries.sort((a,b)=>a.r-b.r || a.c-b.c)) {
      if (r !== previous) output.endRow();
      previous = r;
      const cell = sheet[key];
      const formatted = cell.t === 'e' || (cell.t === 'n' && cell.z &&
        (XLS.SSF.is_date(cell.z) || /^0{2,}$/.test(cell.z)));
      const value = formatted && cell.w ? cell.w : String(cell.v ?? '');
      output.cell(key, value, cell.f);
    }
    output.endRow();
  }
  return output.finish();
}
async function pdf(bytes) {
  // PDF.js warnings must never pollute the service's JSONL stdout.
  console.log = console.warn = () => {};
  const { getDocument } = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const task = getDocument({ data: bytes, isEvalSupported: false, useSystemFonts: true, verbosity: 0 });
  try {
    const document = await task.promise;
    const pages = [];
    let size = 0;
    for (let i = 1; i <= Math.min(document.numPages, 100); i++) {
      const page = await document.getPage(i);
      const items = await page.getTextContent();
      const content = items.items.map((item) => (item.str || '') + (item.hasEOL ? '\n' : ' ')).join('');
      size += Buffer.byteLength(content, 'utf8');
      if (size > limit) throw new Error('PDF 提取文本超过 8 MB，请拆分后重试');
      pages.push(`[第 ${i} 页]\n${content}`);
      page.cleanup();
    }
    if (!pages.some((page) => page.replace(/^\[第 \d+ 页\]/, '').trim())) throw new Error('PDF 无可提取文字，扫描件需先进行 OCR');
    return { content: pages.join('\n\n'), warnings: [
      'PDF 按页提取文字，未进行 OCR，表格布局和图片信息可能缺失。',
      ...(document.numPages > 100 ? [`PDF 共 ${document.numPages} 页，仅提取前 100 页。`] : []),
    ] };
  } catch (error) {
    if (error.name === 'PasswordException') throw new Error('PDF 已加密，请先解密后重试');
    throw error;
  } finally { await task.destroy(); }
}
async function legacyDoc(bytes) {
  const signature = Buffer.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]);
  if (!Buffer.from(bytes.subarray(0, 8)).equals(signature)) throw new Error('不是有效的二进制 DOC 文件，请另存为 DOCX 后重试');
  // Pinned word-extractor 1.0.4: reject encrypted FIBs before decoding text.
  const { default: WordOleExtractor } = await import('word-extractor/lib/word-ole-extractor.js');
  const { default: BufferReader } = await import('word-extractor/lib/buffer-reader.js');
  class CheckedWordExtractor extends WordOleExtractor {
    extractWordDocument(document, buffer) {
      if (buffer.length >= 12 && (buffer.readUInt16LE(10) & 0x0100)) throw new Error('encrypted DOC');
      return super.extractWordDocument(document, buffer);
    }
  }
  try {
    const document = await new CheckedWordExtractor().extract(new BufferReader(Buffer.from(bytes)));
    return { content: document.getBody(), warnings: ['DOC 已本地提取正文文字；图片、批注、页眉页脚未纳入，不执行宏。复杂排版和表格结构可能缺失。'] };
  } catch (error) {
    if (/encrypt|password/i.test(error.message)) throw new Error('DOC 已加密，请先解密后重试');
    throw new Error('DOC 解析失败，请检查文件是否损坏，或另存为 DOCX 后重试');
  }
}
try {
  const bytes = new Uint8Array(workerData.bytes);
  const result = workerData.extension === '.pdf' ? await pdf(bytes)
    : workerData.extension === '.pptx' ? pptx(bytes)
    : workerData.extension === '.docx' ? docx(bytes)
    : workerData.extension === '.doc' ? await legacyDoc(bytes)
    : workerData.extension === '.xls' ? legacyXls(bytes) : xlsx(bytes);
  if (!result.content.trim()) throw new Error('文件没有可分析的文字');
  if (Buffer.byteLength(result.content, 'utf8') > limit) throw new Error(`提取文本超过 ${limit / 1024 / 1024} MB，请拆分后重试`);
  parentPort.postMessage(result);
} catch (error) { parentPort.postMessage({ error: error.message }); }
