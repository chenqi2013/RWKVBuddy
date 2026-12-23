import {parse,parseFragment,serialize,serializeOuter} from 'parse5';
import {prepareSourceReport,bindSourceReport} from './source-report.mjs';
import {pageSubject} from './webpage-intent.mjs';
import {readReportLayout} from './report-layout.mjs';

const escape=value=>String(value).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const text=node=>node.nodeName==='#text'?node.value:(node.childNodes||[]).map(text).join('');
const attrs=node=>Object.fromEntries((node.attrs||[]).map(a=>[a.name,a.value]));
const unitFrom=label=>/(?:万元|亿元|元|%|台|家|人|笔|件|行)(?=[)）\s]|$)/.exec(label)?.[0]||'';
const ratio=label=>/%|率/.test(label);
const missing=raw=>/^(?:[-—–/]|未提供|待核实|N\/A|NA|无)?$/i.test(String(raw??'').trim());
function number(raw,unit='') {
  // Approximate ranges, accounting expressions and mixed units remain text.
  // A chart must not silently turn "约0.8–0.9M" or "未提供" into an exact value.
  const match=/^([+-]?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?)\s*(亿元|万元|元|%|台|家|人|笔|件|行)?$/.exec(String(raw??'').trim());
  if(!match)return null;
  const value=Number(match[1].replaceAll(',','')),explicit=match[2]||'';
  if(!Number.isFinite(value)||Math.abs(value)>Number.MAX_SAFE_INTEGER||explicit&&unit&&explicit!==unit)return null;
  return {value,raw,unit:explicit||unit};
}
function period(label) {
  const source=String(label??'').trim();
  let m=/^(\d{4})[-/年](\d{1,2})(?:月)?(?:[-/](\d{1,2})日?)?$/.exec(source);
  if(m&&Number(m[2])>=1&&Number(m[2])<=12){
    const date=new Date(Date.UTC(Number(m[1]),Number(m[2])-1,Number(m[3]||1)));
    return date.getUTCMonth()===Number(m[2])-1&&date.getUTCDate()===Number(m[3]||1)?date.getTime()/86400000:null;
  }
  m=/^(\d{4})年?(?:[- ]?Q|第)([1-4])(?:季度)?$/i.exec(source);
  if(m)return Date.UTC(Number(m[1]),(Number(m[2])-1)*3,1)/86400000;
  m=/^(\d{1,2})月$/.exec(source);
  if(m&&Number(m[1])>=1&&Number(m[1])<=12)return Number(m[1]);
  m=/^(\d{4})年?$/.exec(source);return m?Date.UTC(Number(m[1]),0,1)/86400000:null;
}
function monthIndex(label){const m=/^(?:(\d{4})[-/年])?(\d{1,2})(?:月)?$/.exec(label);return m?(Number(m[1]||0)*12+Number(m[2])):null;}
function tablesFrom(report) {
  const tables=[];
  for(const block of report.blocks){
    const visit=node=>{
      if(node.tagName==='table'){
        const rows=[];
        const find=part=>{
          if(part!==node&&part.tagName==='table')return;
          if(part.tagName==='tr')rows.push((part.childNodes||[]).filter(c=>['th','td'].includes(c.tagName)).map(c=>text(c).trim()));
          else for(const child of part.childNodes||[])find(child);
        };find(node);
        if(rows.length>1){const headers=rows.shift();tables.push({id:`t${tables.length}`,blockId:block.id,title:block.title,headers,rows});}
        return;
      }
      for(const child of node.childNodes||[])visit(child);
    };visit(parseFragment(block.html));
  }
  return tables;
}
const metricPriority=label=>/营收|收入|销售额/.test(label)?0:/金额|回款/.test(label)?1:/毛利|利润/.test(label)&&!ratio(label)?2:/数量|销量/.test(label)?3:/价/.test(label)?4:5;
function chartFrom(table) {
  // Ranked individual transactions are samples, not a monthly time series.
  if(table.headers.includes('原表行号') && table.headers.includes('原始金额'))return null;
  const timeColumn=table.headers.findIndex(h=>/月份|日期|期间|年月|季度|年度|时间/i.test(h));
  const dimension=timeColumn>=0?timeColumn:Math.max(0,table.headers.findIndex(h=>/区域|产品名称|客户名称|分类|类别|名称/.test(h)));
  const dates=timeColumn>=0;
  const candidates=table.headers.map((label,index)=>({label,index})).filter(c=>c.index!==dimension&&!/编码|编号|序号|订单号|税号/.test(c.label))
    .sort((a,b)=>metricPriority(a.label)-metricPriority(b.label));
  for(const column of candidates){
    const unit=unitFrom(column.label)||(/单位[:：]/.test(table.title)?unitFrom(table.title):'')||(ratio(column.label)?'%':'');
    const points=table.rows.filter(row=>row.length===table.headers.length&&!/^(?:合计|总计|累计)/.test(row[dimension])).map(row=>({label:row[dimension],...number(row[column.index],unit),sourceRow:table.rows.indexOf(row),period:dates?period(row[dimension]):null}));
    if(dates&&(points.some(p=>p.period===null)||new Set(points.map(p=>p.period)).size!==points.length)||new Set(points.map(p=>p.label)).size!==points.length)continue;
    if(points.filter(p=>p.value!==undefined).length<2||points.some(p=>p.unit&&p.unit!==unit))continue;
    // Never group unrelated customers/regions, aggregate rows, fill missing
    // periods or infer a conversion merely to make a chart.
    const dimensions=table.headers.map((h,i)=>i!==dimension&&i!==column.index&&!/编码|编号|序号/.test(h)&&table.rows.some(r=>!missing(r[i])&&!number(r[i],unitFrom(h)))?i:-1).filter(i=>i>=0);
    if(dimensions.some(i=>new Set(table.rows.map(r=>r[i])).size>1))continue;
    if(points.length>24)continue;
    if(dates)points.sort((a,b)=>a.period-b.period);
    return {id:`chart-${table.id}`,tableId:table.id,blockId:table.blockId,title:table.title,metric:column.label,unit,
      column:column.index,kind:dates?'line':'bar',points};
  }
  return null;
}
function indicators(tables) {
  const table=tables.find(t=>t.headers.some(h=>/月份|期间|年月|日期/.test(h)));
  if(!table)return [];
  const date=table.headers.findIndex(h=>/月份|期间|年月|日期/.test(h));
  const scopes=table.headers.map((h,i)=>i!==date&&/区域|地区|客户|产品|部门|名称/.test(h)?i:-1).filter(i=>i>=0);
  if(scopes.some(i=>new Set(table.rows.map(row=>row[i])).size>1))return [];
  const rows=table.rows.map((cells,index)=>({cells,index,date:period(cells[date])})).filter(r=>r.date!==null).sort((a,b)=>a.date-b.date);
  if(!rows.length||new Set(rows.map(r=>r.date)).size!==rows.length)return [];
  const row=rows.at(-1),used=new Set(),result=[];
  const patterns=[h=>/营收|销售额|收入/.test(h),h=>/毛利|利润/.test(h)&&!ratio(h),h=>/毛利率|利润率/.test(h),h=>/未回款|未收款|应收/.test(h)];
  for(const test of patterns){
    const column=table.headers.findIndex((h,i)=>i!==date&&!used.has(i)&&test(h));
    if(column<0)continue;
    const raw=row.cells[column],unit=unitFrom(table.headers[column])||(ratio(table.headers[column])?'%':'');
    if(!number(raw,unit))continue;
    used.add(column);result.push({tableId:table.id,row:row.index,column,label:table.headers[column],raw,unit,period:row.cells[date],scope:[table.title,...scopes.map(i=>row.cells[i])].join(' · ')});
  }
  return result;
}

export function prepareDataReport(answer,{question='',sourceName=''}={}) {
  const prepared=prepareSourceReport(answer),blocks=[];
  const hasTable=node=>node.tagName==='table'||(node.childNodes||[]).some(hasTable);
  for(const node of parseFragment(prepared.body).childNodes){
    const label=text(node).trim(),children=(node.childNodes||[]).filter(n=>n.nodeName!=='#text'||n.value.trim());
    // Models use both Markdown headings and standalone bold section titles,
    // including dates. Keep findings with their table instead of orphan cards.
    const boldTitle=node.tagName==='p'&&children.length===1&&children[0].tagName==='strong'&&label.length<=80&&!/[。；！？!?\n]/.test(label);
    const heading=/^h[1-3]$/.test(node.tagName||'')||boldTitle&&!/^(?:关键发现|主要发现|发现|数据来源|来源|注)[：:]?$/.test(label);
    if(!blocks.length||heading&&blocks.length<48)blocks.push({id:`s${blocks.length}`,title:heading?label:'分析概览',kind:blocks.length?'section':'lead',heading,html:''});
    const block=blocks.at(-1);block.html+=serializeOuter(node);
    if(block.kind!=='lead'&&hasTable(node))block.kind='table';
  }
  const report={...prepared,blocks,shape:{...prepared.shape,blocks:blocks.map(({id,title,kind})=>({id,title,kind}))}},tables=tablesFrom(report);
  const dataBearing=tables.some(t=>t.rows.some(row=>row.some((cell,i)=>
    !/编号|编码|序号|步骤|页码|章节|版本|日期|月份|年份|^ID$/i.test(t.headers[i])&&number(cell))));
  const subject=pageSubject(question,answer);
  if(subject==='document'||(!dataBearing&&(tables.length||subject==='general'&&sourceName&&blocks.length>1))){
    const title=sourceName.replace(/\.[^.]+$/,'').replace(/^\d+[_-]+/,'').replace(/_/g,' · ')||'内容导读';
    return {...report,kind:'document',title,tables,charts:[],indicators:[],dataBearing:false};
  }
  const charts=tables.map(chartFrom).filter(Boolean).sort((a,b)=>Number(b.kind==='line')-Number(a.kind==='line')).slice(0,3);
  return {...report,tables,charts,indicators:indicators(tables),dataBearing};
}
export function dataReportDesign(report) {
  if(report.kind==='document')return {kind:'document',blocks:report.shape.blocks};
  return {blocks:report.shape.blocks,charts:report.charts.map(c=>({id:c.id,title:c.title,kind:c.kind})),hasIndicators:Boolean(report.indicators.length)};
}
export function validDataReportDesign(report,html) {
  const ids=[];let nested=false;
  const visit=(node,inSlot=false)=>{
    if(['script','style','template','svg'].includes(node.tagName))return;
    const id=attrs(node)['data-report-slot'];if(id){ids.push(id);if(inSlot)nested=true;}
    for(const child of node.childNodes||[])visit(child,inSlot||Boolean(id));
  };visit(parse(html));
  return !nested&&JSON.stringify(ids)===JSON.stringify(report.blocks.map(b=>b.id));
}
const num=value=>new Intl.NumberFormat('en-US',{maximumFractionDigits:2}).format(value);
const pointAttrs=(chart,p)=>`data-table="${chart.tableId}" data-row="${p.sourceRow}" data-column="${chart.column}" data-value="${p.value}"`;
export function renderDataChart(chart,accent='#2563eb') {
  const values=chart.points.filter(p=>p.value!==undefined).map(p=>p.value);
  const low=Math.min(0,...values),high=Math.max(0,...values),span=high-low||1;
  const y=v=>Math.round((214-(v-low)/span*150)*100)/100;
  const ticks=[low,(low+high)/2,high];
  let shapes='',labels='';
  const axis=ticks.map(v=>`<line x1="96" x2="600" y1="${y(v)}" y2="${y(v)}" stroke="#e2e8f0"/><text x="88" y="${y(v)+4}" text-anchor="end">${escape(num(v))}</text>`).join('');
  if(chart.kind==='line'){
    const first=chart.points[0].period,last=chart.points.at(-1).period;
    const x=i=>96+(last===first?0:(chart.points[i].period-first)*504/(last-first));let segment=[];
    const flush=()=>{if(segment.length>1)shapes+=`<polyline fill="none" stroke="${accent}" stroke-width="3" points="${segment.join(' ')}"/>`;segment=[];};
    chart.points.forEach((p,i)=>{
      if(i&&monthIndex(p.label)!==null&&monthIndex(chart.points[i-1].label)!==null&&monthIndex(p.label)-monthIndex(chart.points[i-1].label)>1)flush();
      if(p.value===undefined){flush();labels+=`<text x="${x(i)}" y="240" text-anchor="middle">${escape(p.label)}</text>`;return;}
      segment.push(`${x(i)},${y(p.value)}`);
      shapes+=`<circle cx="${x(i)}" cy="${y(p.value)}" r="4" fill="${accent}" ${pointAttrs(chart,p)}><title>${escape(p.label+' · '+p.raw+' '+chart.unit)}</title></circle>`;
      labels+=`<text x="${x(i)}" y="${Math.max(25,y(p.value)-12)}" text-anchor="middle">${escape(p.raw)}</text><text x="${x(i)}" y="240" text-anchor="middle">${escape(p.label)}</text>`;
    });flush();
  }else{
    const width=504/chart.points.length,baseline=y(0);
    chart.points.forEach((p,i)=>{
      const x=96+i*width+width*.2;
      if(p.value!==undefined){shapes+=`<rect x="${x}" y="${Math.min(y(p.value),baseline)}" width="${width*.6}" height="${Math.max(1,Math.abs(baseline-y(p.value)))}" rx="4" fill="${accent}" ${pointAttrs(chart,p)}><title>${escape(p.label+' · '+p.raw+' '+chart.unit)}</title></rect>`;
        labels+=`<text x="${x+width*.3}" y="${p.value<0?Math.min(240,y(p.value)+16):Math.max(25,y(p.value)-10)}" text-anchor="middle">${escape(p.raw)}</text>`;}
      labels+=`<text x="${x+width*.3}" y="240" text-anchor="middle">${escape(p.label)}</text>`;
    });
  }
  return `<section class="chart-card" data-chart="${chart.id}"><h3>${escape(chart.title)}</h3><p class="subtle">${escape(chart.metric)} · ${escape(chart.unit||'单位未注明')} · 来源：原分析表格${chart.points.some(p=>p.value===undefined)?' · 缺失或非精确值见原表，不补零':''}</p><svg viewBox="0 0 640 270" role="img" aria-label="${escape(chart.title+' '+chart.metric)}"><g font-size="11" fill="#475569" font-family="system-ui,sans-serif">${axis}${shapes}${labels}</g></svg></section>`;
}

const css=`*{box-sizing:border-box}body{margin:0;background:#f2f6fc;color:#17243b;font:15px/1.75 system-ui,"Microsoft YaHei",sans-serif}.shell{max-width:1320px;margin:auto;padding:28px}.kicker{font-size:11px;letter-spacing:.15em;color:#64748b;margin:0 0 14px}.layout{display:grid;grid-template-columns:repeat(var(--columns,1),minmax(0,1fr));gap:20px;min-width:0}.wide{grid-column:1/-1}.panel,.chart-card,.metric{min-width:0;background:#fff;border:1px solid #dce5f2;border-radius:16px;box-shadow:0 6px 20px #17396308}.panel{padding:24px}.hero{background:linear-gradient(120deg,#142d52,var(--accent));color:#fff;border:0;padding:30px}.hero h1,.hero h2,.hero h3,.hero strong{color:#fff}.hero h1,.hero h2{font-size:28px}.panel h1,.panel h2,.panel h3{line-height:1.4;margin:0 0 16px;color:var(--accent)}.hero h1,.hero h2,.hero h3{color:white}.panel h3{font-size:19px}.panel p,.panel ul,.panel ol{margin:0 0 14px}.panel>:last-child{margin-bottom:0}.panel li{margin:7px 0}.panel hr{border:0;border-top:1px solid #dce5f2;margin:20px 0}.metrics{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:14px}.metric{padding:20px;border-top:3px solid var(--accent)}.metric-label,.subtle{font-size:12px;color:#64748b}.metric-value{font-size:27px;font-weight:750;color:var(--accent);font-variant-numeric:tabular-nums;margin:8px 0}.metric-unit{font-size:12px;font-weight:400;margin-left:5px}.charts{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:20px}.chart-card{padding:20px}.chart-card:last-child:nth-child(odd){grid-column:1/-1}.chart-card h3{font-size:17px;margin:0 0 5px}.chart-card p{margin:0 0 8px}.chart-card svg{width:100%;height:auto;max-height:300px;display:block}.table-scroll{overflow:auto;border:1px solid #e0e7f0;border-radius:10px;max-width:100%;margin:14px 0}table{width:100%;border-collapse:collapse;font-size:13px;font-variant-numeric:tabular-nums;white-space:nowrap}th,td{text-align:left;padding:11px 13px;border-bottom:1px solid #e5eaf2}th{background:#edf3fc;color:#27456d;font-weight:650}tbody tr:nth-child(even){background:#f8faff}blockquote{border-left:3px solid var(--accent);padding:8px 14px;margin:14px 0;background:#f1f6fd;color:#526782;font-size:13px}.footer{margin-top:24px;font-size:12px;color:#64748b}@media(max-width:850px){.layout,.charts{grid-template-columns:1fr!important}.metrics{grid-template-columns:repeat(2,minmax(0,1fr))}.shell{padding:16px}.panel{padding:18px}}@media(max-width:480px){.metrics{grid-template-columns:1fr}.metric-value{font-size:24px}}`;
const briefStyles='.web-brief{margin:0 0 22px;border-radius:16px;background:#fff;border:1px solid #dce5f2;padding:22px 26px;color:#213349;overflow-wrap:anywhere}.web-brief header{display:flex;align-items:center;gap:10px;font-size:12px;font-weight:600;letter-spacing:.06em;color:var(--accent,#2457a7);margin-bottom:12px}.web-brief header:before{content:"";height:3px;width:24px;background:currentColor}.brief-columns{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(310px,100%),1fr));gap:20px 32px}.web-brief h2{font-size:18px;line-height:1.5;margin:0 0 7px}.web-brief p{font-size:15px;line-height:1.85;margin:0;color:#344866}';

export function renderDataReport(report,design='',brief=[]) {
  const html=renderBaseReport(report,design);
  if(!brief.length)return html;
  const document=report.kind==='document';
  const titles=document?['内容导读','阅读建议']:['重点解读','复核建议'];
  const cards=brief.map(({index,text})=>
    '<div><h2>'+titles[index]+'</h2><p>'+escape(text)+'</p></div>').join('');
  const aside='<aside class="web-brief"><header>AI 网页解读 · 供参考</header><div class="brief-columns">'+cards+'</div></aside>';
  const anchor=document?'<article id="report-content">':'<div class="layout wide"';
  return html.replace('</style>',briefStyles+'</style>').replace(anchor,()=>aside+anchor);
}

function renderBaseReport(report,design){
  if(report.kind==='document')return bindSourceReport(report,design);
  if(typeof report==='string')report=prepareDataReport(report);
  const palette={blue:'#2563eb',emerald:'#087f6b',indigo:'#4f46e5',slate:'#334155'};
  const document=parse(design),visit=node=>{
    if(node.tagName==='meta'){
      const a=attrs(node);
      if(a.name==='report-palette'&&Object.hasOwn(palette,a.content))accent=palette[a.content];
      if(a.name==='report-spacing'&&a.content==='compact')compact=true;
    }
    for(const child of node.childNodes||[])visit(child);
  };let accent=palette.blue,compact=false;visit(document);
  const widgets=`${report.indicators.length?`<div class="metrics wide">${report.indicators.map(k=>`<div class="metric" data-table="${k.tableId}" data-row="${k.row}" data-column="${k.column}"><div class="metric-label">${escape(k.label)}</div><div class="metric-value">${escape(k.raw)}${k.unit&&!k.raw.endsWith(k.unit)?`<span class="metric-unit">${escape(k.unit)}</span>`:''}</div><div class="subtle">${escape(k.period)} · ${escape(k.scope)}</div></div>`).join('')}</div>`:''}${report.charts.length?`<div class="charts wide">${report.charts.map(c=>renderDataChart(c,accent)).join('')}</div>`:''}`;
  const blocks=new Map(report.blocks.map(b=>[b.id,b]));
  const render=node=>{
    if(node.type==='group')return `<div class="layout wide" style="--columns:${node.columns}">${node.children.map(render).join('')}</div>`;
    const block=blocks.get(node.id),lead=block.id===report.blocks[0].id,wide=lead||block.kind==='table';
    return `<section class="panel${wide?' wide':''}${lead&&!block.html.includes('<table')?' hero':''}" data-source-block="${block.id}">${block.html}</section>${lead?widgets:''}`;
  };
  const layout=readReportLayout(report,design);
  const density=compact?'@media(min-width:760px){.layout{gap:14px}.panel{padding:18px}.panel td,.panel th{padding:7px 10px}.hero{padding:22px}}':'';
  return `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="analysis-source-sha256" content="${report.sourceHash}"><title>${escape(report.blocks[0].title)}</title><style>${css}${density}</style></head><body style="--accent:${accent}"><main class="shell"><div class="kicker">ANALYSIS REPORT · 分析结果可视化</div>${render(layout)}<footer class="footer">数字、表格和结论保留自原分析；图形按原表数值绘制，不代表原始资料已全部核验。</footer></main></body></html>`;
}
export function verifyDataReport(html,report,design='',brief=[]) {
  if(serialize(parse(html))!==serialize(parse(renderDataReport(report,design,brief))))throw new Error('数据报告与原分析绑定校验失败');
  return {valid:true,method:'analysis-source-binding',sourceHash:report.sourceHash,contentChecked:true,rawDataChecked:false,
    ...(brief.length?{briefParagraphs:brief.length,briefFactChecked:false}:{})};
}
