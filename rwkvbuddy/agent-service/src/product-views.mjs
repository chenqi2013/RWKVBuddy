const faces=['正面','背面','左侧','右侧','顶部','底部'];
const labels=new Set([...faces,'侧面','细节','未知']);
const six=/[六6]\s*(?:个)?(?:视图|面|视角)|six[\s-]*(?:sides|views)/i;
export const multipleViews=q=>six.test(q)||/多(?:个)?(?:角度|视角|视图|面展示)|全方位|正反面|正背面|multi[\s-]*(?:angle|view)|front and back/i.test(q)||
  [...labels].filter(s=>s!=='未知'&&s!=='细节'&&q.includes(s)).length>=2;

export function selectViews(question,times,annotations,priority,thumbs){
  const wanted=six.test(question)?faces:[...labels].filter(s=>s!=='未知'&&question.includes(s));
  const seen=new Set(),candidates=[];
  for(const v of Array.isArray(annotations)?annotations:[]){
    const id=v?.frame;
    if(!Number.isInteger(id)||id<1||id>times.length||seen.has(id)||!labels.has(v.view)||v.view==='未知'||v.clear===false)continue;
    seen.add(id);
    const rank=priority.indexOf(id);
    candidates.push({id,view:v.view,time:times[id-1],whole:v.whole===true,
      score:(v.whole===true?50:0)+(rank<0?0:12-rank)});
  }
  candidates.sort((a,b)=>b.score-a.score);
  const picked=[];
  function distinct(id){
    if(!thumbs||thumbs.length!==times.length*1024)return !picked.some(v=>v.id===id);
    return !picked.some(v=>{
      let difference=0;
      for(let i=0;i<1024;i++)difference+=Math.abs(thumbs[(id-1)*1024+i]-thumbs[(v.id-1)*1024+i]);
      return difference<5*1024;
    });
  }
  for(const view of new Set([...wanted,...faces,'侧面','细节'])){
    const best=candidates.find(c=>c.view===view&&distinct(c.id));
    if(best&&picked.length<6)picked.push(best);
  }
  // Keep different close-ups without claiming they show missing sides.
  for(const item of candidates){
    if(picked.length>=6)break;
    if(['侧面','细节'].includes(item.view)&&distinct(item.id)&&!picked.some(v=>Math.abs(v.time-item.time)<.5))picked.push(item);
  }
  // No confident labels: show only time-stamped originals, never guessed views.
  if(picked.length<2){
    for(const id of new Set([...priority,...times.map((_,i)=>i+1)])){
      if(picked.length>=4)break;
      if(times[id-1]!=null&&distinct(id)&&!seen.has(id))
        picked.push({id,view:'未知',time:times[id-1],whole:false});
    }
  }
  return {picked,missing:wanted.filter(v=>!picked.some(c=>v===c.view||(v==='侧面'&&['左侧','右侧'].includes(c.view))))};
}

// Independent frames are fitted into cells without stretching or cropping.
// Typography is composed by FFmpeg outside the image content.
export function boardLayout(count,vertical,poster,clean=false){
  if(!Number.isInteger(count)||count<1||count>6)throw Error('没有可用于排版的有效视角');
  let w=poster||vertical?1440:1920,h=poster?1920:vertical?1920:1080;
  const cols=count===1?1:(vertical&&count>=5)||(!poster&&!vertical&&count>2)?3:2;
  const rows=Math.ceil(count/cols);
  const gap=24,left=clean?24:60,top=clean?24:poster?210:120,bottom=clean?24:poster?155:66;
  if(clean){
    const ratio=vertical?9/16:16/9;
    const panel=Math.min((w-left*2-gap*(cols-1))/cols,(h-top-bottom-gap*(rows-1))*ratio/rows);
    w=left*2+gap*(cols-1)+Math.floor(panel/2)*2*cols;
    h=top+bottom+gap*(rows-1)+Math.floor(panel/ratio/2)*2*rows;
  }
  const width=Math.floor((w-left*2-gap*(cols-1))/cols/2)*2;
  const height=Math.floor((h-top-bottom-gap*(rows-1))/rows/2)*2;
  return {w,h,width,height,cells:Array.from({length:count},(_,i)=>({
    x:left+(i%cols)*(width+gap)+(i>=count-count%cols?Math.floor((cols-count%cols)*(width+gap)/2):0),
    y:top+Math.floor(i/cols)*(height+gap)
  }))};
}
