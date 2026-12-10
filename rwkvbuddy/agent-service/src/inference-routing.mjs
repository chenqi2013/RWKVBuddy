import { Provider } from './provider.mjs';
import { Pool } from './runtime.mjs';
import { isIP } from 'node:net';

export function connectionLocation(config = {}) {
  if (config.localModelId || config.inferenceMode === 'local' || config.managedGufo) return 'edge';
  if (config.executionLocation === 'cloud') return 'cloud';
  try {
    const host = new URL(config.baseUrl).hostname.toLowerCase();
    const literal = host.replace(/^\[|\]$/g, '');
    const ip = isIP(literal), [a,b] = literal.split('.').map(Number);
    const privateV4 = ip === 4 && (a === 127 || a === 10 || a === 192 && b === 168 ||
      a === 169 && b === 254 || a === 172 && b >= 16 && b <= 31 || a === 100 && b >= 64 && b <= 127);
    if (host === 'localhost' || host === '[::1]' || privateV4 ||
        ip === 6 && /^(?:f[cd]|fe80:)/.test(literal) || !host.includes('.') && !host.includes(':') ||
        /\.(localhost|local|lan|ts\.net)$/.test(host)) return 'edge';
  } catch { return 'edge'; }
  return 'cloud';
}

export function withConversation(config, conversationId) {
  if (!config) return config;
  return { ...config, ...(connectionLocation(config) === 'cloud'
    ? { sessionId: `rwkvbuddy-${conversationId}`, executionLocation: 'cloud' } : {}) };
}

export function taskDifficulty(stage, payload = {}, context = {}) {
  const reasons = [];
  const question = String(payload.question || context.question || '');
  const conceptQuestion = /^(?:什么是.{1,40}|.{1,40}(?:是什么|是什么意思))[？?。\s]*$/.test(question.trim());
  const text = JSON.stringify(payload);
  const count = Math.max(context.fileCount || 0, payload.project?.coverage?.total || 0);
  if (stage === 'ocr') {
    if ((payload.images?.length || 0) > 1 || (payload.images?.[0]?.length || 0) > 200000)
      reasons.push('图片较大或包含多图，需要更强识别能力');
    if (count >= 5) reasons.push('批量图片资料');
  } else {
    if (text.length > (stage === 'html' ? 6500 : 16000)) reasons.push('分析内容或上下文较长');
    if (stage === 'analysis' && count >= 3) reasons.push('涉及多个资料文件');
    if (stage === 'analysis' && !conceptQuestion && /归因|审计|核算|核对|勾稽|合并报表|交叉验证|差异分析|多维|风险评估|财务分析|趋势分析|敏感性|预测|根因/.test(question + ' ' + (payload.member?.prompt || '')))
      reasons.push('涉及核验、归因或多维分析');
    if (stage === 'html' && (String(payload.answer || '').match(/^\|/gm)?.length || 0) >= 16)
      reasons.push('报告包含较多表格与图表数据');
  }
  return { complex: reasons.length > 0, reason: reasons.join('；') || '任务较简短，优先端侧处理' };
}

export class InferenceRouter {
  constructor(routing, { conversationId, question = '', fileCount = 0, nativeModels, onDecision = () => {} } = {}) {
    if (!['edge', 'cloud', 'hybrid'].includes(routing.mode)) throw new Error('请选择全端侧、全云端或端云混合模式');
    this.mode = routing.mode;
    this.context = { question, fileCount };
    this.onDecision = onDecision;
    this.edge = withConversation(routing.edge, conversationId);
    this.cloud = withConversation(routing.cloud, conversationId);
    this.edgeHtml = withConversation(routing.edgeHtml || routing.edge, conversationId);
    if (this.mode !== 'cloud' && (!this.edge?.model || connectionLocation(this.edge) !== 'edge'))
      throw new Error('请为端侧选择本机或局域网模型连接');
    if (this.mode !== 'edge' && (!this.cloud?.model || connectionLocation(this.cloud) !== 'cloud'))
      throw new Error('请先配置云端模型连接');
    if (this.mode !== 'cloud' && this.edgeHtml && connectionLocation(this.edgeHtml) !== 'edge')
      throw new Error('全端侧与混合模式的端侧网页连接必须位于本机或局域网');
    const providers = new Map();
    this.provider = location => {
      if (!providers.has(location)) {
        const config = this[location];
        const limit = location === 'cloud' ? Math.min(99, config.concurrency || 99) : config.inferenceMode === 'local' ? 1 : config.concurrency || 2;
        if (!Number.isSafeInteger(limit) || limit < 1) throw new Error('模型并发数无效');
        providers.set(location, new Provider(config, new Pool(limit), nativeModels));
      }
      return providers.get(location);
    };
  }
  decide(stage, payload = {}) {
    const difficulty = taskDifficulty(stage, payload, this.context);
    let location = this.mode === 'hybrid' ? difficulty.complex ? 'cloud' : 'edge' : this.mode;
    let reason = this.mode === 'hybrid' ? difficulty.reason : this.mode === 'cloud' ? '用户选择全云端执行' : '用户选择全端侧执行';
    const vision = config => config?.supportsVision !== false && !config?.localModelId && config?.protocol !== 'native';
    if (stage === 'ocr' && !vision(this[location])) {
      const other = location === 'edge' ? 'cloud' : 'edge';
      if (this.mode === 'hybrid' && vision(this[other])) {
        location = other; reason = '所选模型不支持图片，使用另一侧视觉模型';
      } else throw new Error(`${location === 'cloud' ? '云端' : '端侧'}模型不支持图片 OCR，请选择视觉模型或端云混合模式`);
    }
    const config = stage === 'html' && location === 'edge' ? this.edgeHtml : this[location];
    const decision = { mode: this.mode, stage, location, model: config.model, reason, ...(payload.member?.id ? { roleId: payload.member.id } : {}) };
    this.onDecision(decision);
    return { config, decision, location };
  }
  forTask(stage, payload) {
    return this.provider(this.decide(stage, payload).location);
  }
  htmlConfig(answer) {
    const { config, location } = this.decide('html', { answer, question: this.context.question });
    return { ...config, ...(location === 'cloud' ? { htmlTransport: 'openai-chat' } : {}) };
  }
}
