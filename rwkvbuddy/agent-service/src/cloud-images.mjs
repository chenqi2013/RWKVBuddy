import { request } from 'node:https';
import { lookup } from 'node:dns/promises';
import { BlockList, isIP } from 'node:net';
import { channel } from 'node:diagnostics_channel';
import { PNG } from 'pngjs';
import { connection } from './connection.mjs';

const maxImage = 32 * 1024 * 1024;
export const maxCloudReferences = 6;
export const maxReferenceBytes = 64 * 1024 * 1024;
export const imageProfile = config => config?.modelType === 'image' ||
  /^(?:[^/]+\/)?(?:gpt-image(?:-|$)|chatgpt-image-|dall-e-)/i.test(config?.model?.trim() || '');

async function bounded(stream, limit, progress) {
  const chunks = [];
  let size = 0, last = 0;
  for await (const part of stream) {
    size += part.length;
    if (size > limit) throw Error('云端图片响应过大，请降低分辨率后重试');
    chunks.push(part);
    if (progress && Date.now()-last >= 500) {
      progress(size);
      last=Date.now();
    }
  }
  return Buffer.concat(chunks);
}

// Observe the bundled Node fetch implementation's actual request-body flush.
// Bind only to this POST, never to concurrent health checks or other users.
async function postImage(url, options, progress) {
  const created=channel('undici:request:create'), sent=channel('undici:request:bodySent');
  let current, markSent;
  const flushed=new Promise(resolve=>{ markSent=resolve; });
  const capture=({request})=>{
    if(request.method==='POST' && request.origin+request.path===url) current=request;
  };
  const onSent=({request})=>{ if (current && request===current) markSent(); };
  sent.subscribe(onSent);
  try {
    let response;
    created.subscribe(capture);
    try { response=fetch(url,options); }
    finally { created.unsubscribe(capture); }
    // A server may reject a request before the client finishes sending it.
    const first=await Promise.race([response,flushed]);
    if (first) return first;
    progress('image_waiting');
    return await response;
  } finally { sent.unsubscribe(onSent); }
}

// A returned URL is untrusted. Pin the validated public IP, never send API
// credentials to the download host and never follow a redirect.
const blocked = new BlockList();
for (const [net, bits] of [['0.0.0.0',8],['10.0.0.0',8],['100.64.0.0',10],['127.0.0.0',8],
  ['169.254.0.0',16],['172.16.0.0',12],['192.0.0.0',24],['192.168.0.0',16],
  ['198.18.0.0',15],['224.0.0.0',3]]) blocked.addSubnet(net, bits);
async function download(link, signal, progress) {
  const url = new URL(link);
  if (url.protocol !== 'https:' || url.username || url.password || url.port ||
      isIP(url.hostname.replace(/[[\]]/g,''))) throw Error();
  const {address} = await lookup(url.hostname, {family:4});
  if (blocked.check(address)) throw Error();
  return new Promise((resolve,reject) => {
    const req = request(url, {agent:false, family:4, signal,
      lookup: (_name,_opts,done) => done(null,address,4)}, res => {
      if (res.statusCode !== 200) { res.destroy(); reject(Error()); return; }
      bounded(res,maxImage,progress).then(resolve,reject);
    });
    req.on('error',reject);
    req.end();
  });
}

function apiError(status, raw) {
  // Providers may echo a key, signed URL, file path or the complete prompt.
  // Classify the error locally instead of retaining the raw response.
  let data = {};
  try { data = JSON.parse(raw)?.error || {}; } catch {}
  const detail = [data.code,data.type,data.message,data.param].join(' ');
  const reason = /quota|balance|billing|余额|额度/i.test(detail) || status === 402 ? '请检查余额和生图额度'
    : status === 401 ? '请检查 API Key'
    : /safety|moderation|policy|敏感|违规/i.test(detail) ? '服务商拒绝了这次内容，请调整描述或参考图'
    : status === 403 || /model_not_found|model.*(available|exist|access)|permission|模型|分组|渠道/i.test(detail) ? '请核对生图模型 ID、密钥分组和模型权限'
    : status === 404 || status === 405 ? '请核对 API 根地址和服务商支持的图片接口'
    : status === 429 ? '服务商限流，请稍后再试'
    : /size|resolution|尺寸/i.test(detail) ? '服务不支持所选尺寸，请选择自动尺寸'
    : /image|multipart|format|图片格式/i.test(detail) ? '请核对图片格式和服务商支持的生图接口'
    : '请检查模型、参数和服务商的生图权限';
  return Error('云端生图 HTTP '+status+'，'+reason);
}

export function imageTimeoutSeconds(config) {
  return Math.min(3600,Math.max(30,Number(config.requestTimeoutSeconds)||300));
}

export async function requestCloudImage(config, prompt, signal, {references=[], size, progress=()=>{}}={}) {
  if (!imageProfile(config) || !config.model?.trim() || config.executionLocation !== 'cloud' ||
      !config.apiKey || !config.baseUrl) throw Error('请选择云端生图模型并填写 API Key');
  if (!prompt?.trim()) throw Error('请输入图片描述');
  const {baseUrl,headers}=connection(config);
  const fields = { model:config.model.trim(), prompt:prompt.trim(), n:1 };
  if (['1024x1024','1536x1024','1024x1536'].includes(size)) fields.size=size;
  if (references.length > maxCloudReferences) throw Error('云端生图最多支持 6 张参考图');
  const endpoint = references.length ? '/images/edits' : '/images/generations';
  let body;
  if (references.length) {
    body = new FormData();
    for (const [key,value] of Object.entries(fields)) body.set(key,String(value));
    const multi = references.length > 1;
    for (const [index,reference] of references.entries()) {
      const name = multi ? 'input-'+(index+1) : 'input';
      body.append(multi ? 'image[]' : 'image',
        new Blob([reference.bytes],{type:'image/'+reference.format}),name+'.'+reference.format);
    }
    for (const key of Object.keys(headers)) if(key.toLowerCase()==='content-type') delete headers[key];
  } else body=JSON.stringify(fields);
  const timeout=imageTimeoutSeconds(config);
  const deadline=AbortSignal.any([signal,AbortSignal.timeout(timeout*1000)]);
  try {
    progress('image_sending');
    const response=await postImage(baseUrl+endpoint,{method:'POST',headers,body,signal:deadline,redirect:'error'},progress);
    progress('image_receiving',0,response.status);
    if (!response.ok) {
      const raw=await bounded(response.body,65536).catch(()=>null);
      throw apiError(response.status,raw?.toString());
    }
    const raw=await bounded(response.body,46*1024*1024,bytes=>progress('image_receiving',bytes));
    let result;
    try { result=JSON.parse(raw); } catch { throw Error('云端生图未返回有效 JSON，请检查图片接口'); }
    if(result?.error) throw apiError(response.status,raw.toString());
    const item=result?.data?.[0];
    let bytes;
    if (typeof item?.b64_json==='string' && item.b64_json) {
      bytes=Buffer.from(item.b64_json.replace(/^data:image\/\w+;base64,/,''),'base64');
    } else if (typeof item?.url==='string' && item.url) {
      progress('image_downloading');
      try { bytes=await download(item.url,deadline,count=>progress('image_downloading',count)); }
      catch { throw Error('云端已返回链接，但图片下载失败，请检查网络或让服务返回 b64_json'); }
    } else throw Error('云端未返回 data[0].b64_json 或图片链接，请确认是否支持同步图片接口');
    progress('image_checking',bytes.length);
    if (!bytes.length || bytes.length>maxImage) throw Error('云端图片为空或超过 32 MB');
    if (bytes.subarray(0,8).toString('hex')==='89504e470d0a1a0a') {
      try {
        if(bytes.readUInt32BE(16)*bytes.readUInt32BE(20)>40000000) throw Error();
        PNG.sync.read(bytes);
      } catch { throw Error('云端返回的 PNG 无效或超过 4000 万像素'); }
      return {bytes,format:'png'};
    }
    if(bytes.subarray(0,3).toString('hex')==='ffd8ff')return {bytes,format:'jpeg'};
    if(bytes.toString('ascii',0,4)==='RIFF' && bytes.toString('ascii',8,12)==='WEBP')return {bytes,format:'webp'};
    throw Error('云端返回的图片格式无效，需 PNG、JPEG 或 WebP');
  } catch(error) {
    signal.throwIfAborted();
    if(deadline.aborted || error.cause?.code==='UND_ERR_HEADERS_TIMEOUT' || error.cause?.code==='UND_ERR_BODY_TIMEOUT')
      throw Error('等待云端生图响应超时，请先检查服务商记录，避免重复计费');
    if(error instanceof TypeError)throw Error('云端生图连接失败，请检查 API 地址和网络');
    throw error;
  }
}
