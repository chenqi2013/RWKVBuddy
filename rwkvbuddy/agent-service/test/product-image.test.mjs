import test from 'node:test';
import assert from 'node:assert/strict';
import {PNG} from 'pngjs';
import {applyMatte,completeProduct,editBounds,mergeRegion} from '../src/product-image.mjs';
import {selectViews,boardLayout,multipleViews} from '../src/product-views.mjs';

test('the product mask retains logo pixels and drops small detached edge fragments',()=>{
  const image=new PNG({width:128,height:128});
  image.data.fill(137);
  const scores=new Float32Array(1024*1024).fill(-12);
  assert.equal(applyMatte(image,scores),null);
  for(let y=100;y<900;y++)scores.fill(10,y*1024+220,y*1024+820);
  for(let y=945;y<1024;y++)scores.fill(10,y*1024+900,y*1024+1024);
  const box=applyMatte(image,scores);
  assert.equal(box.clipped,false);
  assert.equal(completeProduct(box,true),true);
  const pixel=(x,y)=>Array.from(image.data.subarray((y*128+x)*4,(y*128+x+1)*4));
  assert.deepEqual(pixel(64,64),[137,137,137,255]);
  assert.equal(pixel(125,125)[3],0);
  assert.equal(pixel(8,60)[3],0);
  assert.equal(applyMatte(image,scores.fill(10)),null);
});

test('detached camera and label do not qualify as a complete device even inside the frame',()=>{
  const image=new PNG({width:128,height:128});
  const scores=new Float32Array(1024*1024).fill(-12);
  for(let y=100;y<560;y++)scores.fill(10,y*1024+200,y*1024+490);
  for(let y=650;y<800;y++)scores.fill(10,y*1024+220,y*1024+700);
  assert.equal(applyMatte(image,scores),null);
  for(const box of [null,{fill:.48,coverage:.14,clipped:false},{fill:.92,coverage:.05,clipped:false},
    {fill:.91,coverage:.65,clipped:true}])assert.equal(completeProduct(box,true),false);
});

test('region bounds clamp context to the image and lock every pixel outside the box',()=>{
  const source=new PNG({width:400,height:320});
  source.data.fill(200);
  for(const b of [[0,0,.01,.001],[0,0,1,2],[-.5,.4,1,1],null,[],[0,.2,1,NaN],[1,1,0,0]])
    assert.throws(()=>editBounds(b,source),/选/);
  const box=editBounds([.75,.6,1,1],source);
  assert.equal(box.left+box.width,400);
  assert.equal(box.top+box.height,320);
  const patch=new PNG(box);
  patch.data.fill(17);
  const result=mergeRegion(source,patch,box);
  assert.equal(result.data[(245*400+350)*4],17);
  for(let y=0;y<320;y++)for(let x=0;x<400;x++){
    if(x<300||y<192)assert.equal(result.data.readUInt32BE((y*400+x)*4),0xc8c8c8c8);
  }
});

test('real views prefer complete frames, suppress duplicate pixels and report absent sides',()=>{
  assert.equal(multipleViews('保留平板外观，展示六个面'),true);
  assert.equal(multipleViews('鼠标正面、侧面、背面、底部'),true);
  assert.equal(multipleViews('突出平板正面'),false);
  const views=selectViews('六面展示',[.5,1.5,2.5,3.5],[
    {frame:1,view:'背面',whole:false},{frame:2,view:'背面',whole:true},
    {frame:3,view:'正面'},{frame:4,view:'底部'},{frame:0,view:'顶部'}
  ],[1,2],Buffer.concat([10,50,90,51].map(v=>Buffer.alloc(1024,v))));
  assert.deepEqual(views.picked.map(v=>v.id),[3,2]);
  assert.deepEqual(views.missing,['左侧','右侧','顶部','底部']);
  for(const annotations of [undefined,[],[{frame:1,view:'未知'}],[{frame:42,view:'正面'}]]){
    const fallback=selectViews('六面展示',[1,2],annotations,[1,2]);
    assert.equal(fallback.missing.length,6);
    assert.deepEqual(fallback.picked.map(v=>v.time),[1,2]);
  }
});

test('one to six real frames fit in the poster and cover in both orientations',()=>{
  for(const portrait of [false,true])for(const poster of [false,true])for(const clean of [false,true]){
    for(let count=1;count<=6;count++){
      const {w,h,width,height,cells}=boardLayout(count,portrait,poster,clean);
      assert.equal(cells.length,count);
      for(const [i,{x,y}] of cells.entries()){
        assert.ok(x>=0&&x+width<=w&&y>=0&&y+height<=h);
        for(const a of cells.slice(0,i))assert.ok(Math.abs(a.x-x)>=width||Math.abs(a.y-y)>=height);
      }
    }
  }
});
