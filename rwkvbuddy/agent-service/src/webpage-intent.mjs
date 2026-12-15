// Keep an explicitly requested code example, but do not feed a second, embedded
// web page back to the page designer as evidence for a new answer.
export function pageSourceAnswer(question, answer) {
  if (/(?:源码|代码|编程|source code|html example)/i.test(question)) return answer;
  const page = /(?:^|\n)[ \t]*(?:\x60{3}(?:html)?\s*)?<(?:!doctype\s+html\s*>|html\b)/i.exec(answer);
  const hasPage = page && /<\/html\s*>\s*(?:\x60{3})?\s*$/i.test(answer);
  const source = hasPage ? answer.slice(0, page.index) : answer;
  // A model can also announce the page in a standalone closing paragraph
  // even when it correctly leaves the actual HTML to the design stage.
  const body = source.replace(/\n\s*(?:下面|接下来|以下)(?:将)?(?:为您|为你|给您|给你)?(?:生成|制作)(?:一个|一份)?(?:HTML)?网页(?:[，,](?:直观)?展示[^。\n]{1,60})?[。！：:]?\s*$/i, '');
  if (!hasPage && body === answer) return answer;
  const prose = body.replace(/(?:^|\n)[ \t]*(?:(?:以下|下面|这是|为您|已为)[^\n]{0,32})?(?:网页|HTML)(?:代码|页面|源码)?[：:]\s*$/i, '')
    .replace(/\n[ \t]*---\s*$/, '').trimEnd();
  return prose.trim() ? prose : answer;
}

// Use the question for intent only. A document may quote instructions about
// revenue, charts or SQL without containing any measured business results.
export function pageSubject(question, answer) {
  const request = String(question || '').replace(/\s+/g, '');
  const intro = answer.slice(0, 300);
  if (/(?:是什么的?内容|讲了什么|说了什么|写了什么|主要内容是什么|(?:介绍|解读|概括|解释|总结|概述).{0,12}(?:文件内容|文档内容|提示词|说明书|使用方法)|(?:文件|文档|材料|提示词).{0,8}(?:是什么|用途|怎么用|讲什么))/.test(request) ||
      /(?:文件内容概要|文档内容概述|(?:这|该|本|是).{0,40}(?:提示词模板|提示词文档|使用指南|操作手册|说明书)|^#{1,3}\s*.*(?:提示词|使用指南|操作手册))/im.test(intro)) return 'document';
  const metric = /(?:营收|收入|销售额|成本|利润|毛利|净利|销量|预算|支出|同比|环比|增长率)/;
  const figure = /^(?:率|合计|总额|约|为|达到?|共|计|[：:\s*￥¥$]){0,10}[-+]?\d[\d,.]*(?!\d)(?!\s*[年月日])/;
  if (answer.split(metric).slice(1).some(after => figure.test(after)) ||
      (metric.test(answer) && /^\s*\|.*\|\s*[-+￥¥$]?\d[\d,.]*\s*[%％万元亿台件]*\s*\|/m.test(answer))) return 'business';
  return 'general';
}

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
  const direct = /(?:帮我|请|给我|直接)(?:把[^，。？?\n]{0,20})?(?:生成|制作|做成|设计)|(?:生成|制作|做)(?:一个|一份|三个|3个)|(?:并|最后|然后|再)(?:生成|制作|做成)网页[。！! ]*$/.test(text);
  if (create.test(text) && (!explanation || direct)) return { generate: true, source: 'user', reason: '用户明确要求生成网页或可视化页面' };
  if (explanation || text.length < 10 || /(?:只|仅|生成|制作|导出|输出).{0,12}(?:Word|PDF|Excel|Markdown|docx|xlsx)/i.test(text))
    return { generate: false, source: 'default', reason: '本轮为普通问答、技术说明或指定其他交付格式' };
  return { generate: recommendation === true, source: recommendation === true ? 'primary-model' : 'default',
    reason: recommendation === true ? String(reason || '主模型判断本轮适合网页展示').slice(0,200) : '本轮未要求网页，直接展示回答' };
}
