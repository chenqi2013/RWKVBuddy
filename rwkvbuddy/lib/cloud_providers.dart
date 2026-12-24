import 'inference_routing.dart';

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
