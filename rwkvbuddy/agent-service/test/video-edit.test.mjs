import test from 'node:test';
import assert from 'node:assert/strict';
import {scanShots,shortlist,parseSpeech,assemble,subtitles} from '../src/video-edit.mjs';

function frame(kind,shift=0){
  const buf=Buffer.alloc(96*54);
  for(let i=0;i<buf.length;i++){
    const x=i%96+shift,y=Math.floor(i/96);
    buf[i]=kind==='flat'?127:kind==='black'?0:
      kind==='stripes'?(Math.floor(x/5)%2?210:50):(Math.floor(y/6)%2?160:10);
  }
  return buf;
}
const seconds=(kind,n)=>Array.from({length:n*6},()=>frame(kind));

test('timeline pass finds hard cuts, rejects empty and blurry shots, and filters repeated takes',()=>{
  const frames=[...seconds('stripes',3),...seconds('flat',2),...seconds('black',2),
    ...seconds('horizontal',4),...seconds('stripes',3)];
  const {shots,scenes}=scanShots(Buffer.concat(frames),14,6);
  assert.equal(scenes,5);
  const {candidates,rejected,duplicates}=shortlist(shots,14,10);
  assert.equal(rejected,2);
  assert.equal(duplicates,1);
  assert.deepEqual(candidates.map(s=>s.start),[0,7]);
  // Two visually alike shots with different words are not interchangeable.
  assert.equal(shortlist(shots,14,10,[{start:0,end:2},{start:11,end:14}]).duplicates,0);
});

test('unstable motion has lower priority than a steady take',()=>{
  const stable=seconds('stripes',5);
  const shaky=stable.map((_,i)=>frame('stripes',i%2?4:0));
  const score=frames=>scanShots(Buffer.concat(frames),5,6).shots[0].score;
  assert.ok(score(shaky)<score(stable));
});

const shots=[0,5,10].map(start=>({start,end:start+5,peak:start+2.5}));
const script={clips:[{id:3,seconds:3,purpose:'开场 | 展示'},{id:3,seconds:2},{id:900},{id:1,seconds:3}]};
test('script can reorder visuals but cannot inject bounds or repeat shots',()=>{
  const {segments,selected}=assemble(shots,script,15,6);
  assert.equal(selected,true);
  assert.deepEqual(segments.map(s=>[s.start,s.end]),[[11,14],[1,4]]);
  assert.ok(!segments[0].purpose.includes('|'));
  assert.equal(assemble(shots,{clips:[{id:null}]},15,10).selected,false);
});

test('spoken cues keep source order, stay whole, and SRT times follow the cuts',()=>{
  const cues=parseSpeech({transcription:[
    {text:'[music]',offsets:{from:0,to:490}},
    {text:'第一段',offsets:{from:600,to:3200}},
    {text:'不能重复',offsets:{from:700,to:1500}},
    {text:'第二段',offsets:{from:11000,to:14000}},
  ]},15);
  assert.equal(cues.length,2);
  const {segments}=assemble(shots,script,15,6,cues);
  assert.deepEqual(segments.map(s=>[s.start,s.end]),[[.6,3.6],[11,14]]);
  const srt=subtitles(cues,segments);
  assert.match(srt,/00:00:00,000 --> 00:00:02,600\n第一段/);
  assert.match(srt,/00:00:03,000 --> 00:00:06,000\n第二段/);
  assert.equal(subtitles([],segments),'');
});

test('a small overrun preserves the entire sentence instead of losing the opening',()=>{
  const cues=[{start:.32,end:5.41},{start:5.41,end:8.17},{start:8.17,end:10.47}];
  const plan=assemble(shots,script,11,10,cues);
  assert.equal(plan.continuous,true);
  assert.deepEqual(plan.segments.map(s=>[s.start,s.end]),[[.32,10.47]]);
});

test('long recordings have a bounded model request and do not overlap selected intervals',()=>{
  const {shots}=scanShots(Buffer.concat(seconds('stripes',90)),90,6);
  const words=[{start:0,end:90}];
  assert.ok(shortlist(shots,90,15,words).candidates.length<=8);
  for(const n of [6,10,15,30,60]){
    const {segments}=assemble(shots,null,90,n);
    assert.ok(segments.every((s,i)=>s.start>=0&&s.end<=90&&s.start<s.end&&(!i||s.start>=segments[i-1].end)));
    assert.ok(segments.reduce((time,s)=>time+s.end-s.start,0)<=n+.01);
  }
});
