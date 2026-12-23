// Reserve one token per ASCII digit: long account numbers, timestamps and
// spreadsheet addresses can be tokenized digit by digit by local models.
// Keep the original UTF-8 estimate for other text and JSON escapes.
export function estimateTokens(value) {
  const text = typeof value === 'string' ? value : JSON.stringify(value);
  let bytes = Buffer.byteLength(text, 'utf8');
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code >= 48 && code <= 57) bytes++;
  }
  return Math.ceil(bytes / 2);
}
// A terminal newline closes the last line. Count internal blank lines and
// preserve original offsets so saved snapshots and read_file agree.
export function textLineCount(text) {
  let count = text && !text.endsWith('\n') ? 1 : 0;
  for (let i = text.indexOf('\n'); i !== -1; i = text.indexOf('\n', i + 1)) count++;
  return count;
}
// Document requests need input space even when a saved profile requests a
// completion larger than the server's whole window. Apply this to the wire too.
export function documentOutput(config={},requested=config?.maxTokens) {
  const window=Number(config?.contextWindowTokens)||32768;
  return Math.max(256,Math.min(Number(requested)||4096,Math.floor(window/4),65536));
}
export function documentCapacity(config) {
  const window=Number(config?.contextWindowTokens)||32768;
  return window-Math.min(4096,Math.floor(window/4));
}
export function sourceTokenBudget(configs={},context={}) {
  const candidates=Array.isArray(configs)?configs:[configs];
  const overhead=estimateTokens(context);
  return Math.max(0,...candidates.map(config=>Math.floor(documentCapacity(config)-documentOutput(config)-overhead)));
}
export function prefix(text,budget) {
  if(estimateTokens(JSON.stringify(text))<=budget)return text;
  let lo=0,hi=text.length;
  while(lo<hi){const middle=Math.ceil((lo+hi)/2);if(estimateTokens(JSON.stringify(text.slice(0,middle)))<=budget)lo=middle;else hi=middle-1;}
  // Do not split a UTF-16 surrogate pair.
  if(lo&&/[\uD800-\uDBFF]/.test(text[lo-1]))lo--;
  const newline=text.lastIndexOf('\n',lo-1);
  return text.slice(0,newline>=0?newline+1:lo);
}
// Keep the local catalog separate from the model request. Final packing happens
// after the role, conversation, tools and instructions are all known.
export function documentCatalog(entries) {
  const unique=[],byHash=new Map();
  for(const [source,file] of entries){
    const first=file.hash && byHash.get(file.hash);
    if(first && first.file.content===file.content){
      (first.record.duplicatePaths??=[]).push(source.path);
      continue;
    }
    const record={...source,id:`E${unique.length+1}`,...(file.workbook?{workbook:file.workbook}:{}),
      totalCharacters:file.content.length,totalLines:textLineCount(file.content),
      excerpt:'',providedCharacters:0,textComplete:false,start:1,end:0,ranges:[],textRanges:[]};
    unique.push(record);
    if(file.hash)byHash.set(file.hash,{file,record});
  }
  return unique;
}
export function sourceContext(entries,{tokenBudget=sourceTokenBudget(),defer=false}={}) {
  if(defer)return documentCatalog(entries);
  if(!entries.length)return [];
  const records=entries.map(([source,file])=>{const {excerpt,textComplete,providedCharacters,nextStartLine,nextStartCharacter,textRanges,ranges,start,end,...metadata}=source;return {...metadata,
    ...(file.workbook?{workbook:file.workbook}:{}),
    totalCharacters:file.content.length,totalLines:textLineCount(file.content),
  };});
  const overhead=estimateTokens(records)+records.length*192;
  if(overhead>tokenBudget)throw new Error('资料目录和工作表清单已超过当前模型上下文预算，请减少文件或配置更大的上下文窗口');
  let remaining=Math.max(0,tokenBudget-overhead),pending=entries.map((entry,index)=>({index,cost:estimateTokens(JSON.stringify(entry[1].content))}));
  const quotas=entries.map(()=>0);
  // Small files release their unused share; a large first file cannot starve
  // every other attachment of its source text.
  while(pending.length){
    const share=Math.floor(remaining/pending.length),small=pending.filter(item=>item.cost<=share);
    if(!small.length){for(const item of pending)quotas[item.index]=share;break;}
    for(const item of small){quotas[item.index]=item.cost;remaining-=item.cost;}
    pending=pending.filter(item=>item.cost>share);
  }
  return records.map((source,index)=>{
    const content=entries[index][1].content,excerpt=prefix(content,quotas[index]);
    const complete=excerpt.length===content.length;
    const end=complete?source.totalLines:textLineCount(excerpt);
    return {...source,start:1,end,ranges:end?[{start:1,end}]:[],textRanges:excerpt?[[0,excerpt.length]]:[],
      excerpt,providedCharacters:excerpt.length,textComplete:complete,
      ...(complete?{}:{nextStartLine:excerpt.split('\n').length,nextStartCharacter:excerpt.length-(excerpt.lastIndexOf('\n')+1)})};
  });
}
export function readTextPage(content,args={},maxTokens=4096) {
  const lines=content.split('\n');
  const totalLines=lines.length-(lines.at(-1)===''?1:0);
  const start=Math.max(1,Math.floor(Number(args.startLine)||1));
  if(start>totalLines)throw new Error(`起始行超出文件范围，共 ${totalLines} 行`);
  const character=Math.max(0,Math.floor(Number(args.startCharacter)||0));
  if(character>lines[start-1].length)throw new Error('起始字符超出当前行范围');
  const count=Math.max(1,Math.min(200,Math.floor(Number(args.lineCount)||100)));
  const startOffset=lines.slice(0,start-1).reduce((sum,line)=>sum+line.length+1,0)+character;
  const selected=lines.slice(start-1,start-1+count).join('\n').slice(character);
  const text=prefix(selected,maxTokens);
  if(!text.length&&selected.length)throw new Error('当前上下文预算不足以读取下一段正文');
  const endOffset=startOffset+text.length;
  const end=start+text.split('\n').length-1;
  const nextLine=content.slice(0,endOffset).split('\n').length;
  const nextCharacter=endOffset-(content.lastIndexOf('\n',endOffset-1)+1);
  // A page ending at a line boundary can advance directly over the separator.
  const separator=content[endOffset]==='\n';
  const hasMore=endOffset+(separator?1:0)<content.length;
  return {text,startLine:start,startCharacter:character,endLine:text.endsWith('\n')?end-1:end,totalLines,
    startOffset,endOffset:endOffset+(separator?1:0),hasMore,
    nextStartLine:hasMore?nextLine+(separator?1:0):null,nextStartCharacter:hasMore?(separator?0:nextCharacter):null};
}
export function addTextRange(source,page) {
  source.textRanges??=[];source.textRanges.push([page.startOffset,page.endOffset]);
}
export function compactReadHistory(results,maxTokens) {
  for(const item of results.slice(0,-1)){
    if(estimateTokens(results)<=maxTokens)break;
    if(item.result?.text){item.result={...item.result,text:'',compacted:true,note:'此前正文已从上下文移出，可按原路径和游标重新 read_file；读取记录与原文仍保留在任务中'};}
    if(item.result?.entries?.length>12)item.result={...item.result,entries:item.result.entries.slice(0,12),compacted:true};
    if(item.result?.matches?.length>6)item.result={...item.result,matches:item.result.matches.slice(0,6),compacted:true};
  }
}
