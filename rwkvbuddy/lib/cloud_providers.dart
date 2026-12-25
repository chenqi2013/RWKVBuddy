import 'inference_routing.dart';

bool isImageModelId(String id) => RegExp(
  r'^(?:[^/]+/)?(?:gpt-image(?:-|$)|chatgpt-image-|dall-e-)',
  caseSensitive: false,
).hasMatch(id.trim());

bool isImageConnection(Map<String, dynamic> profile) =>
    profile['modelType'] == 'image' ||
    isImageModelId(profile['model']?.toString() ?? '');

bool requestsImage(String question) {
  final text = question.trim().toLowerCase();
  if (RegExp(
    r'(?:不要|不需要|不用|别)(?:直接|帮我)?(?:画|生成|生图|出图|制作)|如何|怎么|怎样|提示词|教程|接口|代码|失败|报错|为什么|能否|可以吗|支持吗|prompt|how (to|do)|(?:do not|don.t) (generate|draw|paint|create)',
  ).hasMatch(text))
    return false;
  return RegExp(
    r'^(?:请|帮我|给我|麻烦|再|重新|直接|想要|我要|我想|你|能|一下|[，, ])*(?:画(?:一[个只幅张]|个|只|出|幅|张)|生图|文生图|绘制一|生成一张(?!表))'
    r'|(?:生图|出图)(?:[，,。：:！! ]|$)|(?:生成|画)图[，,。：:！! ]'
    r'|(?:生成|绘制|制作|设计|做|画|创作|重绘|绘画|渲染|出一张).{0,28}(?:图片|图像|海报|插画|插图|壁纸|照片|效果图|宣传图|主图|封面图|头像|一张图|一幅画)'
    r'|^(?:please )?(?:draw|paint|illustrate)\b|(?:create|make|generate|design)\b.{0,30}\b(?:image|picture|poster|illustration|photo|wallpaper)\b',
  ).hasMatch(text);
}

bool requestsImageEdit(String question) =>
    RegExp(
      r'^(?:请|再|帮我|给我|继续|把|将|基于|这张|上[一张轮]|修改|换|改|调|去|加|让|背景|颜色|文字|make|edit|change|remove|add)',
      caseSensitive: false,
    ).hasMatch(question.trim()) &&
    RegExp(
      r'改|换|去掉|移除|调整|变成|加上|加个|添加|重绘|亮一|暗一|放大|缩小|make|edit|change|remove|add',
      caseSensitive: false,
    ).hasMatch(question) &&
    !RegExp(r'如何|怎么|提示词|为什么|代码|[?？]').hasMatch(question);

/// Starter IDs only. The account's model list or a manual ID takes precedence.
class CloudProvider {
  final String id;
  final String name;
  final String url;
  final List<String> models;
  final String? hint;
  const CloudProvider(this.id, this.name, this.url, this.models, {this.hint});
}

final cloudProviders = <CloudProvider>[
  const CloudProvider('openai', 'OpenAI', 'https://api.openai.com/v1', [
    'gpt-4.1',
    'gpt-4.1-mini',
    'gpt-5-mini',
  ]),
  const CloudProvider('deepseek', 'DeepSeek', 'https://api.deepseek.com/v1', [
    'deepseek-flash',
    'deepseek-v4-pro',
  ]),
  const CloudProvider(
    'gemini',
    'Google Gemini',
    'https://generativelanguage.googleapis.com/v1beta/openai',
    ['gemini-3.5-flash', 'gemini-3.7-flash'],
  ),
  const CloudProvider(
    'anthropic',
    'Anthropic Claude',
    'https://api.anthropic.com/v1',
    ['claude-sonnet-4-6', 'claude-opus-5-6'],
    hint: '使用 Claude 的 OpenAI 兼容接口，部分原生参数不可用。',
  ),
  const CloudProvider(
    'qwen',
    '通义千问',
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    ['qwen-plus', 'qwen4-max', 'qwen-flash'],
    hint: '默认使用北京地域，其他地域请填写对应的百炼兼容地址。',
  ),
  const CloudProvider(
    'doubao',
    '豆包',
    'https://ark.cn-beijing.volces.com/api/v3',
    ['doubao-seed-2-2-turbo-261215', 'doubao-seed-2-0-pro-260215'],
    hint: '也可填写火山方舟控制台的推理接入点 ID（ep-…）。',
  ),
  const CloudProvider('glm', '智谱 GLM', 'https://open.bigmodel.cn/api/paas/v4', [
    'glm-5.4',
    'glm-5.3-flash',
  ]),
  CloudProvider('rwkv', 'RWKV 云端', cloudRoutingPreset['baseUrl'] as String, [
    cloudRoutingPreset['model'] as String,
  ]),
  const CloudProvider(
    'custom',
    '自定义 API',
    '',
    [],
    hint: '填写 OpenAI 兼容服务的 API 根地址，可使用自定义路径。',
  ),
];

CloudProvider providerFor(Map<String, dynamic> profile) {
  final url = (profile['baseUrl'] as String? ?? '').replaceFirst(
    RegExp(r'/+$'),
    '',
  );
  return cloudProviders.firstWhere(
    (p) => profile['cloudProvider'] != null
        ? p.id == profile['cloudProvider']
        : p.url == url,
    orElse: () => cloudProviders.last,
  );
}
