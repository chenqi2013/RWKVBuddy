import { mkdirSync, renameSync, unlinkSync, readFileSync, writeFileSync, existsSync, lstatSync, realpathSync } from 'node:fs';
import { randomUUID, createHash } from 'node:crypto';
import { basename, join, resolve, dirname, extname, parse, relative, isAbsolute, sep } from 'node:path';
import { zipSync, unzipSync } from 'fflate';
import ExcelJS from 'exceljs';
import { XMLParser } from 'fast-xml-parser';

// The generated Office file and its embedded preview share the same A4 geometry.
// Keep line breaks inside a paragraph so re-reading the exported DOCX preserves data.
const margin=50, pageHeight=841.89, pageWidth=595.28;
export function documentLines(content){
  let pageBreak=false;
  const lines=[];
  for(const line of content.split(/\r?\n/)){
    if(line.trim()==='<!-- pagebreak -->'){pageBreak=true;continue;}
    const h=line.match(/^(#{1,3})\s+(.*)/);
    lines.push({text:h?h[2]:line,heading:h?h[1].length:0,pageBreak});
    pageBreak=false;
  }
  return lines;
}
function style(heading){
  const size=[11,21,16,13][heading]||11;
  return {size,height:size+6,color:heading?'234F58':'212733'};
}
export function paginate(lines){
  const pages=[[]];
  let y=margin;
  for(const {text,heading,pageBreak} of lines){
    const {size,height,color}=style(heading);
    // SimHei is a fixed-pitch CJK font. Reserve space for Word punctuation and font substitution.
    const limit=Math.floor((pageWidth-2*margin-12)*2/size);
    let width=0,part='',first=true;
    function flush(last){
      if(y>margin && (first&&pageBreak || y+height+(heading?24:0)>pageHeight-margin)){
        pages.push([]);y=margin;
      }
      pages.at(-1).push({text:part,heading,size,color,height,y,after:last?5:0,first,last});
      y+=height+(last?5:0);
      first=false;width=0;part='';
    }
    for(const ch of text){
      const units=ch==='\t'?8:ch.codePointAt(0)<128?1:2;
      if(width+units>limit)flush(false);
      part+=ch;width+=units;
    }
    flush(true);
  }
  return pages;
}
export async function renderWord(content){
  const {Document,Packer,Paragraph,HeadingLevel,TextRun,LineRuleType}=await import('docx');
  const children=[];
  for(const [index,page] of paginate(documentLines(content)).entries()){
    let runs=[];
    for(const [n,line] of page.entries()){
      const {text,size,color,heading,height,last,after}=line;
      const start=n-runs.length;
      runs.push(new TextRun({text,font:'SimHei',size:size*2,color,...(runs.length?{break:1}:{})}));
      if(!last&&n+1<page.length)continue;
      children.push(new Paragraph({children:runs,
        ...(heading?{heading:[HeadingLevel.HEADING_1,HeadingLevel.HEADING_2,HeadingLevel.HEADING_3][heading-1]}:{}),
        pageBreakBefore:index>0&&start===0,keepNext:false,keepLines:false,widowControl:false,
        spacing:{before:0,after:after*20,line:height*20,lineRule:LineRuleType.EXACT}}));
      runs=[];
    }
  }
  const m=margin*20;
  return Packer.toBuffer(new Document({sections:[{properties:{page:{
    size:{width:Math.round(pageWidth*20),height:Math.round(pageHeight*20)},
    margin:{top:m,bottom:m,left:m,right:m}}},children}]}));
}
export async function renderDocument(lines){
  const {default:PDFDocument}=await import('pdfkit');
  const pdf=new PDFDocument({size:'A4',margin});
  const parts=[];
  const done=new Promise((ok,fail)=>pdf.on('data',b=>parts.push(b)).on('end',()=>ok(Buffer.concat(parts))).on('error',fail));
  const font=join(process.env.WINDIR||'C:/Windows','Fonts','simhei.ttf');
  if(existsSync(font))pdf.font(font);
  else if(lines.some(l=>/[^\x00-\xff]/.test(l.text)))throw Error('PDF 中文字体不可用');
  else pdf.font('Courier');
  for(const [i,page] of paginate(lines).entries()){
    if(i)pdf.addPage();
    for(const {text,size,color,y} of page){
      pdf.fontSize(size).fillColor('#'+color).text(text||' ',margin,y,{lineBreak:false});
    }
  }
  pdf.end();
  return done;
}
function checked(root,run,f){
  if(!f||basename(f.name)!==f.name||/[\\/:]/.test(f.name)||!/^[\da-f-]{36}$/.test(run.id))throw Error('无效产物');
  const dir=join(root,run.id,'outputs'),path=join(dir,f.name);
  if(lstatSync(dir).isSymbolicLink()||lstatSync(path).isSymbolicLink()||!lstatSync(path).isFile())throw Error('仅支持普通文件');
  const bytes=readFileSync(path);
  if(createHash('sha256').update(bytes).digest('hex')!==f.hash)throw Error('文件已更改，请使用原始版本');
  return {path,bytes};
}
// Reuse only the verified uncaptioned artwork from a previous run.
export function artworkBytes(root,run,name){
  if(!['视频原帧.png','原图.png','创意主图.png'].includes(name))throw Error('无效的主图版本');
  const f=run.deliverables.find(item=>item.name===name&&item.format==='png'&&!item.imported);
  return checked(root,run,f).bytes;
}
// Only a user-chosen, completed image may be imported via the desktop file picker.
export function attachImage(root,run,source){
  if(!/^[a-f0-9-]{36}$/.test(run.id)||run.status==='running')throw Error('请等待当前轮次结束');
  const stat=lstatSync(source);
  if(!stat.isFile()||stat.isSymbolicLink()||stat.size>16*1024*1024)throw Error('请使用 16 MB 以内的本机图片');
  const data=readFileSync(source);
  const ext=extname(source).toLowerCase();
  if(!(ext==='.png' && data.subarray(0,8).toString('hex')==='89504e470d0a1a0a' ||
      ['.jpg','.jpeg'].includes(ext)&&data.subarray(0,3).toString('hex')==='ffd8ff'))throw Error('请选择 PNG 或 JPEG 成图');
  const dir=join(root,run.id,'outputs');
  mkdirSync(dir,{recursive:true});
  if(lstatSync(dir).isSymbolicLink())throw Error('无效成果目录');
  const hash=createHash('sha256').update(data).digest('hex');
  const prev=run.deliverables||[];
  if(prev.some(item=>item.hash===hash))throw Error('本轮已有此图');
  const id=randomUUID(),name=parse(source).name+'-'+id.slice(0,8)+ext;
  const path=join(dir,name), record=join(root,run.id,'run.json');
  const file={id,name,format:ext.slice(1),path,bytes:data.length,hash,imported:true};
  writeFileSync(path,data,{flag:'wx'});
  try {
    writeFileSync(record+'.image',JSON.stringify({...run,deliverables:[...prev,file]}),{flag:'wx'});
    renameSync(record+'.image',record);
  }catch(e){unlinkSync(path);throw e;}
  return file;
}
export function saveArtifact(root,run,f,cmd){
  const {bytes}=checked(root,run,f);
  const dir=realpathSync(cmd.directory);
  const name=cmd.name||f.name;
  const inside=relative(realpathSync(root),dir);
  if(!isAbsolute(inside)&&inside!=='..'&&!inside.startsWith('..'+sep))throw Error('请将文件保存到任务数据目录之外');
  if(/[\\/:*?"<>|\x00-\x1f]/.test(name)||name.startsWith('.')||extname(name).toLowerCase()!==extname(f.name).toLowerCase())throw Error('保存名称无效');
  let dest=join(dir,name);
  if(existsSync(dest)&&!cmd.conflict)return {exists:true,path:dest};
  const {name:stem,ext}=parse(name);
  if(cmd.conflict==='both')for(let n=2;existsSync(dest);n++) dest=join(dir,stem+' ('+n+')'+ext);
  if(existsSync(dest)&&(lstatSync(dest).isSymbolicLink()||lstatSync(dest).nlink>1))throw Error('不能覆盖链接');
  if(dirname(dest)!==dir)throw Error('请选择工作区目录');
  writeFileSync(dest,bytes,{flag:cmd.conflict==='replace'?'w':'wx'});
  return {path:dest};
}

export async function artifact(root,run,cmd){
  const f=run.deliverables?.find(e=>e.id===cmd.fileId);
  if(cmd.action==='zip'){
    const files=Object.create(null);
    for(const item of run.deliverables)files[item.name]=checked(root,run,item).bytes;
    if(!Object.keys(files).length||extname(cmd.path).toLowerCase()!=='.zip')throw Error('请选择 ZIP 存档');
    let dest=resolve(cmd.path);
    if(existsSync(dest)&&!cmd.conflict)return {exists:true,path:dest};
    const {dir,name}=parse(dest);
    if(cmd.conflict==='both')for(let n=2;existsSync(dest);n++) dest=join(dir,name+' ('+n+').zip');
    if(existsSync(dest)&&(lstatSync(dest).isSymbolicLink()||lstatSync(dest).nlink>1))throw Error('不能覆盖链接');
    writeFileSync(dest,zipSync(files),{flag:cmd.conflict==='replace'?'w':'wx'});
    return {path:dest};
  }
  if(cmd.action==='save')return saveArtifact(root,run,f,cmd);
  const {path,bytes}=checked(root,run,f);
  if(['open','folder'].includes(cmd.action))return {path};
  if(f.format==='xlsx'){
    const book=new ExcelJS.Workbook();
    await book.xlsx.load(bytes);
    const sheets=book.worksheets.map(sheet=>{
      const rows=[];
      sheet.eachRow({includeEmpty:true},row=>{
        const values=[];
        for(let i=1;i<=sheet.columnCount;i++){
          const cell=row.getCell(i);
          values.push(cell.formula?String(cell.result??'无缓存计算值'):cell.text);
        }
        rows.push(values);
      });
      return {name:sheet.name,rows};
    });
    return {sheets,path};
  }
  if(f.format==='docx'){
    const content=unzipSync(bytes,{filter:e=>e.name==='word/document.xml'})['word/document.xml'];
    const parser=new XMLParser({removeNSPrefix:true,ignoreAttributes:false,parseTagValue:false,trimValues:false});
    const ps=parser.parse(Buffer.from(content).toString('utf8')).document.body.p;
    const lines=[ps].flat().map(p=>({
      pageBreak:p?.pPr?.pageBreakBefore!=null && !['false','0'].includes(p.pPr.pageBreakBefore['@_val']),
      heading:Number(p?.pPr?.pStyle?.['@_val']?.match(/\d/)?.[0]||0),
      text:[p?.r].flat().map(r=>r?.t?.['#text']??r?.t??'').join('')
    }));
    const pdf=join(root,run.id,f.hash+'-a4-v2.pdf');
    if(!existsSync(pdf)){
      const data=await renderDocument(lines);
      if(!existsSync(pdf))writeFileSync(pdf,data,{flag:'wx'});
    }
    if(!lstatSync(pdf).isFile())throw Error('无效预览文件');
    return {path,pdf};
  }
  if(f.format==='pdf')return {path,pdf:path};
  if(f.format==='mp4')return {path,video:path};
  if(['png','jpg','jpeg','bmp','webp'].includes(f.format)){
    const original=f.originalId && run.deliverables.find(x=>x.id===f.originalId && x.format==='png');
    return {path,image:path,...(original?{sourceImage:checked(root,run,original).path}:{})};
  }
  return {path,text:bytes.toString('utf8')};
}
