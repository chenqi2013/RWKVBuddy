export const gufoRelease = {
  name: 'gufo-v0.38.1-windows-x86_64.zip', version: '0.38.1', size: 350117754,
  sha256: '0d2fa68e17bdc6aa20709f5e9f159fc8b33cceeac8d87553778c8558f4bcce0d',
  executableSha256: '66352a4b2dbfc165d9e0fafa34e0ddad9a3dab5d3962630cfea2b4a6921f5828',
  url: 'https://github.com/gufo-org/gufo/releases/download/v0.38.1/gufo-v0.38.1-windows-x86_64.zip',
};
export function runtimeSources(source = 'auto') {
  const mirror = { ...gufoRelease, url: `https://ghfast.top/${gufoRelease.url}` };
  if (source === 'github') return [gufoRelease];
  if (source === 'mirror') return [mirror, gufoRelease];
  if (source === 'auto') return [mirror, gufoRelease];
  throw new Error('请选择有效的组件下载源');
}
const hf = 'https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/8078d149286eec7193795413b9e0643da6d11fa1/';
const ms = 'https://www.modelscope.cn/models/unsloth/Inkling-2-Mini-GGUF/resolve/e630ba7c34fed91180ed7de2dc6f82370beb8627/';
export const inklingAssets = [
  { role: 'modelPath', name: 'Inkling-2-Mini-UD-Q4_K_XL.gguf', size: 17629760736,
    sha256: 'e64276656f072e9b2197a61723667cbdb71da66a716ffd966e572c21088f3cd3' },
  { role: 'visionPath', name: 'mmproj-BF16.gguf', size: 641805760,
    sha256: '2c165c78790e78a3f45a2d1e9e931083e52ee69d45ff2a0dc9c281fdf1a666e7' },
  { role: 'draftPath', name: 'dspark-Inkling-2-Mini-Q8_0.gguf', size: 503889952,
    sha256: '3da00cf7c31bbe5662b3c0d373ecf782d74d32ef43990acc158ce60c2add72e0' },
];
export function modelAssets(mirror = 'modelscope', draft = true) {
  if (!['modelscope', 'huggingface', 'hfmirror'].includes(mirror)) throw new Error('请选择有效的模型下载源');
  return inklingAssets.filter(asset => draft || asset.role !== 'draftPath').map(asset => ({ ...asset,
    url: mirror === 'modelscope' ? (asset.role === 'draftPath' ? ms.replace('e630ba7c34fed91180ed7de2dc6f82370beb8627', 'b41e65659ee5619fcb34f3564e3da426af918a8e') : ms) + asset.name : (mirror === 'hfmirror' ? hf.replace('huggingface.co', 'hf-mirror.com') : hf) + asset.name }));
}
