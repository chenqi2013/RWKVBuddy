import {statSync} from 'node:fs';
import {homedir} from 'node:os';
import {join} from 'node:path';

export const imageRoot = process.env.RWKVBUDDY_IMAGE_DIR || join(homedir(), 'QwenImage');

const mage = {
  encoder: 'Qwen3VL-4B-Instruct-Q4_K_M.gguf',
  vae: 'mage_flow_vae_bf16.safetensors',
};
const presets = [
  {...mage, id:'mage', name:'Mage-Flow Turbo Q8', weights:'mage_flow_turbo_q8_0.gguf'},
  {...mage, id:'mage-bf16', name:'Mage-Flow Turbo BF16', weights:'mage_flow_turbo_bf16.safetensors'},
  {
    id:'flux', name:'FLUX.2 Klein 4B',
    weights:'flux-2-klein-4b-Q8_0.gguf', encoder:'Qwen3-4B-Q4_K_M.gguf',
    vae:'full_encoder_small_decoder.safetensors',
  },
  {
    id:'qwen', name:'Qwen-Image 2512',
    weights:'qwen-image-2512-Q4_K_M.gguf', encoder:'Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf',
    vae:'qwen_image_vae.safetensors', lora:'Qwen-Image-2512-Lightning-4steps-V1.0-bf16',
  },
];

function installed(root, model) {
  const files = [model.weights, model.encoder, model.vae];
  if(model.vision)files.push(model.vision);
  if (model.lora) files.push(model.lora+'.safetensors');
  try {
    return files.every(name => {
      const info = statSync(join(root,'models',name));
      return info.isFile() && info.size > 0;
    });
  } catch {
    return false;
  }
}

const editors=[
  presets.find(p=>p.id==='flux'),
  {...mage,id:'mage-edit',name:'Mage-Flow Edit Turbo',weights:'mage_flow_edit_turbo_bf16.safetensors',
    vision:'mmproj-Qwen3VL-4B-Instruct-F16.gguf'},
];

export function studioModels(root=imageRoot){
  return editors.filter(m=>installed(root,m)).map(({id,name})=>({id,name}));
}

export function studioRequest(prompt,options,count,seed,root=imageRoot){
  if(!Number.isInteger(count)||count<1||count>6)throw Error('商业精修需要 1–6 张参考图');
  const model=editors.find(m=>(!options.studioModel||options.studioModel===m.id)&&installed(root,m));
  if(!model)throw Error('精修模型或视觉编码器缺失，请检查本机权重或切换精修模型');
  const dir=join(root,'models');
  const [width,height]=options.posterDetail?[768,1024]:[576,768];
  const args=['--diffusion-model',join(dir,model.weights),'--llm',join(dir,model.encoder),'--vae',join(dir,model.vae),
    ...(model.vision?['--llm_vision',join(dir,model.vision)]:[]),
    '--backend','vulkan0','--attn-type','flash','--steps','4','--cfg-scale','1','--sampling-method','euler',
    ...Array.from({length:count},(_,i)=>['--ref-image','studio-'+i+'.png']).flat(),
    '--prompt-file','prompt.txt','-W',String(width),'-H',String(height),'-s',String(seed),'-o','art.png','-t','8'];
  return {text:prompt.replace(/[<>\x00-\x1f]/g,' ').slice(0,2200),args,
    info:{model:model.name,modelId:model.id,width,height,seed,steps:4,backend:'Vulkan',referenceCount:count}};
}

// Only a preset ID crosses the desktop IPC boundary. Never accept paths or flags from a prompt.
export function posterModels(root = imageRoot) {
  return presets.filter(p => installed(root,p)).map(({id,name}) => ({id,name}));
}

export function posterRequest(description, options, seed, root = imageRoot) {
  return diffusionRequest(description,options,seed,root,true);
}

export function textImageRequest(prompt,options,seed,root=imageRoot){
  return diffusionRequest(prompt,options,seed,root,false);
}

function diffusionRequest(description,options,seed,root,backgroundOnly){
  const requested = options.posterModel ?? 'auto';
  const model = presets.find(p => (requested === 'auto' || p.id === requested) && installed(root,p));
  if (!model) throw Error(requested === 'auto'
    ? '未找到完整的海报模型，请安装 Mage-Flow Turbo、FLUX.2 Klein 或 Qwen-Image'
    : '所选海报模型不可用，请检查权重文件或改用自动选择');
  const dir = join(root,'models');
  const hd=model.lora||options.posterDetail===true;
  const ratio=backgroundOnly?'3:4':options.aspectRatio??'3:4';
  if(!['3:4','1:1','4:3'].includes(ratio))throw Error('不支持的图片比例');
  const [width,height]=ratio==='1:1'?(hd?[1024,1024]:[768,768]):
    ratio==='4:3'?(hd?[1024,768]:[768,576]):(hd?[768,1024]:[576,768]);
  // Only background compositing can exclude products, people and typography.
  const prompt=description.replace(/[<>\x00-\x1f]/g,' ').trim();
  if(!backgroundOnly&&!prompt)throw Error('请输入要生成的画面描述');
  const text=(backgroundOnly?'极简商业摄影棚场景，纯背景，'+prompt+
    '。柔和自然光，干净高级，大面积留白，无商品，无字，无人。':prompt)+
    (model.lora ? ' <lora:'+model.lora+':1>' : '');
  const args = [
    '--diffusion-model',join(dir,model.weights),'--llm',join(dir,model.encoder),'--vae',join(dir,model.vae),
    '--backend','vulkan0','--attn-type','flash','--steps','4','--cfg-scale','1','--sampling-method','euler',
    ...(model.lora ? ['--lora-model-dir',dir,'--mmap','--flow-shift','3'] : []),
    '--prompt-file','prompt.txt','-W',String(width),'-H',String(height),'-s',String(seed),'-o',backgroundOnly?'background.png':'art.png','-t','8',
  ];
  return {text,args,info:{model:model.name,modelId:model.id,width,height,seed,steps:4,backend:'Vulkan'}};
}

// Reference editing requires an encoder and an instruction-conditioned image model.
// Poster background presets remain unchanged for ordinary product photography.
export function artworkRequest(prompt, options, seed, root=imageRoot, referenceSize) {
  const model=presets.find(p=>p.id==='flux');
  if(!installed(root,model))throw Error('修改主图需要本机 FLUX.2 Klein 4B 模型及编码器，请安装后重试。');
  const dir=join(root,'models');
  const size=options.posterDetail===true?1024:768;
  const ratio=referenceSize?referenceSize.width/referenceSize.height:1;
  if(!Number.isFinite(ratio)||ratio<1/6||ratio>6)throw Error('图片过长，请先裁剪到宽高比 1:6 至 6:1 之间。');
  // FLUX uses a 16-pixel grid. Keep the input framing on non-square photos.
  const width=Math.round(size*Math.min(1,ratio)/16)*16;
  const height=Math.round(size*Math.min(1,1/ratio)/16)*16;
  const text=prompt.replace(/[<>\x00-\x1f]/g,' ').slice(0,1200);
  const args=['--diffusion-model',join(dir,model.weights),'--llm',join(dir,model.encoder),
    '--vae',join(dir,model.vae),'--backend','vulkan0','--attn-type','flash',
    '--steps','4','--cfg-scale','1','--sampling-method','euler','--ref-image','reference.png',
    '--prompt-file','prompt.txt','-W',String(width),'-H',String(height),'-s',String(seed),'-o','art.png','-t','8'];
  return {text,args,info:{model:model.name,modelId:model.id,width,height,seed,steps:4,backend:'Vulkan'}};
}
