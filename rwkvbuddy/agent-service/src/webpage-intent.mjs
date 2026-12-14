// An explicit format conversion or a repeat of the last page needs the
// original answer, not a fresh analysis or a description of a webpage.
export function reusePageAnswer(question, parent) {
  if (!parent?.answer?.trim() || !['completed','partial'].includes(parent.status)) return false;
  const text = question.replace(/\s+/g, '').replace(/[。！!]+$/, '');
  const request = text.replace(/^(?:请)?(?:帮我|给我|麻烦)?/, '');
  if (/^(?:把|将)?(?:刚才的?|上面的?|上轮的?|上一轮的?)?(?:分析结果|分析|结论|回答|结果|内容|报告)?(?:重新|再)?(?:生成|输出|做成|转成|转换为|制作|导出)(?:一个|一份|一次|个)?(?:html(?:网页|页面)?|网页|可视化看板)$/i.test(request))
    return true;
  const wasPage = parent.htmlGeneration?.decision?.generate === true ||
    ['completed','partial'].includes(parent.htmlGeneration?.status);
  return wasPage && !parent.deliverables?.some(file => file.format !== 'html') &&
    /^(?:再(?:次)?生成(?:一次|一遍|一个|一份)?|重新生成(?:一次|一遍)?|再来一次|重做一次|再做一遍)$/.test(request);
}

// The user's current request wins over a model recommendation or past turns.
export function webpageIntent(question, recommendation = false, reason = '') {
  const text = String(question || '').trim();
  const page = '(?:网页|HTML|看板|仪表盘|可视化(?:报告|页面)?|dashboard|web\\s?page)';
  const noPage = new RegExp(`(?:不要|不用|无需|不需要|不必|别)\\s*(?:再|额外|自动)?\\s*(?:生成|制作|输出|导出)?\\s*(?:[一三123]个)?${page}`, 'i');
  if (noPage.test(text) || /(?:只|仅)(?:要|需|需要|用)?(?:文字|文本|回答)|直接(?:回答|文字回复)/.test(text))
    return { generate: false, source: 'user', reason: '本轮要求文字回答或明确不生成网页' };
  const create = new RegExp(`(?:生成|制作|设计|做成|做|输出|导出|转成|转换为|呈现为|展示为).{0,16}${page}|(?:create|build|generate|make).{0,24}${page}`, 'i');
  const explanation = /(?:怎么|如何|为什么|是什么|原理|参数|模板|prompt|提示词|报错|连接失败|速度)/i.test(text);
  const capability = new RegExp(`(?:支持|能不能|能否|会不会|可以|会|能).{0,6}(?:生成|制作|写).{0,8}${page}`, 'i');
  const generationQuestion = new RegExp(`(?:生成|制作|写).{0,8}${page}.{0,8}(?:需要多久|要多久|耗时|需要多少|多少钱|是否收费)`, 'i');
  if ((capability.test(text) && /[吗么？?]$/.test(text) && !/(?:帮我|给我|为我|把|将)/.test(text)) || generationQuestion.test(text))
    return { generate: false, source: 'default', reason: '本轮询问网页生成的能力、耗时或费用' };
  if (/^(?:请)?(?:解释|介绍|说明|教我|告诉我)?(?:怎么|如何|为什么)|^(?:how|why|what|explain)\b/i.test(text))
    return { generate: false, source: 'default', reason: '本轮询问方法或原理，不是生成网页' };
  const direct = /(?:帮我|请|给我|直接)(?:把[^，。？?\n]{0,20})?(?:生成|制作|做成|设计)|(?:生成|制作|做)(?:一个|一份|三个|3个)/.test(text);
  if (create.test(text) && (!explanation || direct)) return { generate: true, source: 'user', reason: '用户明确要求生成网页或可视化页面' };
  if (explanation || text.length < 10 || /(?:只|仅|生成|制作|导出|输出).{0,12}(?:Word|PDF|Excel|Markdown|docx|xlsx)/i.test(text))
    return { generate: false, source: 'default', reason: '本轮为普通问答、技术说明或指定其他交付格式' };
  return { generate: recommendation === true, source: recommendation === true ? 'primary-model' : 'default',
    reason: recommendation === true ? String(reason || '主模型判断本轮适合网页展示').slice(0,200) : '本轮未要求网页，直接展示回答' };
}
