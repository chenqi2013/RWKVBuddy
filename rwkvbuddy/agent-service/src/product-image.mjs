import { PNG } from 'pngjs';
import {readFile,writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {imageRoot} from './poster-models.mjs';

export const cutoutModel=join(imageRoot,'models','BiRefNet_lite.onnx');
const side=1024;
const clamp=(n,a,b)=>Math.min(b,Math.max(a,n));

// The box is in displayed image coordinates. Give the editor some surrounding
// context, but only copy the requested region back to the original pixels.
export function editBounds(box,{width,height}){
  if(!Array.isArray(box)||box.length!==4||!box.every(n=>Number.isFinite(n)&&n>=0&&n<=1))
    throw Error('请在图片上框选需要修改的范围');
  const [x,y,r,b]=box.map((n,i)=>Math.round(n*(i%2?height:width)));
  if(r-x<4||b-y<4)throw Error('选区太小，请扩大修改范围');
  const size=Math.max(96,Math.round(Math.max(r-x,b-y)*1.55));
  const w=Math.min(width,size),h=Math.min(height,size);
  const left=clamp(Math.round((x+r-w)/2),0,width-w);
  const top=clamp(Math.round((y+b-h)/2),0,height-h);
  return {x,y,r,b,left,top,width:w,height:h};
}

export function mergeRegion(original,patch,rect){
  const {x,y,r,b,left,top,width,height}=rect;
  if(patch.width!==width||patch.height!==height)throw Error('选区尺寸与生成图不符');
  const feather=clamp(Math.round(Math.min(r-x,b-y)*.035),1,12);
  for(let j=y;j<b;j++)for(let i=x;i<r;i++){
    const alpha=Math.min(1,Math.min(i-x+1,r-i,j-y+1,b-j)/feather);
    const dst=4*(j*original.width+i),src=4*((j-top)*width+i-left);
    for(let k=0;k<3;k++)original.data[dst+k]+=Math.round((patch.data[src+k]-original.data[dst+k])*alpha);
  }
  return original;
}

export async function insertPatch(work,rect){
  const load=async file=>PNG.sync.read(await readFile(join(work,file)));
  const result=mergeRegion(await load('reference.png'),await load('patch.png'),rect);
  await writeFile(join(work,'art.png'),PNG.sync.write(result));
}

function normalize(image){
  const means=[.485,.456,.406],std=[.229,.224,.225];
  const pixels=new Float32Array(3*side*side);
  for(let y=0;y<side;y++){
    const row=Math.floor((y+.5)*image.height/side)*image.width;
    for(let x=0;x<side;x++){
      const i=(row+Math.floor((x+.5)*image.width/side))*4;
      for(let k=0;k<3;k++)pixels[k*side*side+y*side+x]=(image.data[i+k]/255-means[k])/std[k];
    }
  }
  return pixels;
}

// A hand intruding at an edge is often detected as a second foreground object.
// Only discard small, detached edge fragments when one subject clearly dominates.
function trimEdges(mask,solid){
  const queue=new Int32Array(mask.length),visited=new Uint8Array(mask.length);
  let retained=0,largest=0;
  for(let i=0;i<mask.length;i++){
    if(visited[i]||mask[i]===0)continue;
    let n=1,edge=false;
    visited[i]=1;queue[0]=i;
    for(let j=0;j<n;j++){
      const k=queue[j],x=k%side;
      if(x===0||x===side-1||k<side||k>=mask.length-side)edge=true;
      for(const v of [x?k-1:-1,x<side-1?k+1:-1,k-side,k+side]){
        if(!visited[v]&&mask[v]>0){visited[v]=1;queue[n++]=v;}
      }
    }
    if(edge&&n<solid*.18){
      for(let j=0;j<n;j++)mask[queue[j]]=0;
    }else{
      retained+=n;
      largest=Math.max(largest,n);
    }
  }
  return largest/Math.max(1,retained);
}

export function applyMatte(image,scores){
  const {width:w,height:h,data}=image;
  const mask=new Float32Array(side*side);
  let solid=0;
  for(let i=0;i<mask.length;i++){
    const p=1/(1+Math.exp(-scores[i]));
    mask[i]=clamp((p-.08)/.55,0,1);
    if(p>.9)solid++;
  }
  // A blank or ambiguous matte must never trigger whole-object regeneration.
  if(solid<mask.length*.01||solid>mask.length*.98)return null;
  const connected=trimEdges(mask,solid);
  let left=w,top=h,right=-1,bottom=-1,area=0;
  for(let y=0;y<h;y++)for(let x=0;x<w;x++){
    const u=clamp((x+.5)*side/w-.5,0,side-1),v=clamp((y+.5)*side/h-.5,0,side-1);
    const l=Math.floor(u),t=Math.floor(v),r=Math.min(l+1,side-1),b=Math.min(t+1,side-1);
    const a=u-l,c=v-t;
    const p=(mask[t*side+l]*(1-a)+mask[t*side+r]*a)*(1-c)+(mask[b*side+l]*(1-a)+mask[b*side+r]*a)*c;
    data[4*(y*w+x)+3]=Math.round(p*255);
    if(p>.5){
      area++;
      left=Math.min(left,x);right=Math.max(right,x);top=Math.min(top,y);bottom=Math.max(bottom,y);
    }
  }
  if(right<=left||bottom<=top)return null;
  const width=right-left+1,height=bottom-top+1;
  const fill=area/(width*height);
  // A camera cluster plus an inventory label can have a plausible bounding box
  // even after the entire chassis disappeared. Reject separated fragments.
  if(connected<.8||fill<.34)return null;
  return {left,top,width,height,fill,coverage:area/(w*h),clipped:left===0||top===0||right===w-1||bottom===h-1};
}

export function completeProduct(box,flatDevice=false){
  return !!box&&!box.clipped&&box.fill>=(flatDevice ? .56 : .34)&&box.coverage>=(flatDevice ? .12 : .04);
}

// Isolate native segmentation in one cancellable child per job. All filenames
// are supplied by the pipeline, never interpolated from the model's response.
async function cutout(files){
  const first=files[0]==='--first-device'||files[0]==='--first-product';
  const flatDevice=first&&files.shift()==='--first-device';
  const {default:ort}=await import('onnxruntime-node');
  const session=await ort.InferenceSession.create(cutoutModel,{intraOpNumThreads:8,executionProviders:['cpu']});
  try{
    const boxes=[];
    for(const file of files){
      const image=PNG.sync.read(await readFile(file));
      const input=new ort.Tensor('float32',normalize(image),[1,3,side,side]);
      const {output_image:output}=await session.run({input_image:input});
      const box=applyMatte(image,output.data);
      input.dispose();output.dispose();
      if(box)await writeFile('cut-'+file,PNG.sync.write(image,{deflateLevel:3}));
      boxes.push(box);
      if(first&&completeProduct(box,flatDevice))break;
    }
    process.stdout.write(JSON.stringify(boxes));
  }finally{await session.release();}
}

if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)await cutout(process.argv.slice(2));
