import {readFileSync,writeFileSync,renameSync,mkdirSync} from 'node:fs';
import {dirname} from 'node:path';
import {createHash} from 'node:crypto';

export const routingHash = text => createHash('sha256').update(String(text)).digest('hex').slice(0,24);
export function routingFeatures(text) {
  const chars=String(text).toLowerCase().replace(/\s+/g,' ').slice(0,3000);
  return [...new Set(Array.from({length:Math.max(0,chars.length-1)},(_,i)=>routingHash(chars.slice(i,i+2))))].slice(0,256);
}
function similarity(a,b) {
  const right=new Set(b);const shared=a.filter(x=>right.has(x)).length;
  return shared/Math.max(1,a.length+right.size-shared);
}

// Store measured outcomes and one-way feature hashes, never prompts or credentials.
export class RoutingMemory {
  constructor(path) {this.path=path;this.rows=[];this.load();}
  load() {
    if(!this.path)return;
    try {const value=JSON.parse(readFileSync(this.path,'utf8'));this.rows=Array.isArray(value.rows)?value.rows.filter(r=>
      typeof r.model==='string' && Array.isArray(r.features) && typeof r.success==='boolean').slice(-500):[];}catch{this.rows=[];}
  }
  save() {
    if(!this.path)return;
    try {mkdirSync(dirname(this.path),{recursive:true});writeFileSync(this.path+'.tmp',JSON.stringify({version:1,rows:this.rows.slice(-500)}));renameSync(this.path+'.tmp',this.path);}catch{}
  }
  add(descriptor,config,{success,elapsedMs,source='structure',conversationId=''}) {
    this.load();
    this.rows.push({stage:descriptor.stage,task:descriptor.task,features:descriptor.features,
      model:routingHash(`${config.baseUrl}|${config.model}|${config.localModelId||''}`),
      success,elapsedMs:Math.max(0,elapsedMs||0),source,conversation:routingHash(conversationId),at:Date.now()});
    this.rows=this.rows.slice(-500);this.save();
  }
  lookup(descriptor,config) {
    const key=routingHash(`${config.baseUrl}|${config.model}|${config.localModelId||''}`);
    const rows=this.rows.filter(r=>r.model===key && r.stage===descriptor.stage && (r.task===descriptor.task||r.task==='unclassified') &&
      Date.now()-r.at<30*86400000 && similarity(descriptor.features,r.features)>=.18).slice(-20);
    return {count:rows.length,passed:rows.filter(r=>r.success).length,
      verifiedPassed:rows.filter(r=>r.success&&r.source==='verified').length,
      probability:(1+rows.filter(r=>r.success).length)/(2+rows.length),
      latencyMs:rows.length?rows.reduce((sum,r)=>sum+r.elapsedMs,0)/rows.length:null};
  }
  correction(conversationId,stage) {
    this.load();const previous=this.rows.findLast(r=>r.conversation===routingHash(conversationId)&&r.stage===stage&&r.success);
    if(previous){previous.success=false;previous.source='user_correction';this.save();}
  }
}
