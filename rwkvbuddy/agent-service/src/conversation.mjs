import {estimateTokens, sourceTokenBudget} from './source-context.mjs';

// Keep the same recent branch that the desktop restores, never sibling runs.
export const HISTORY_DEPTH = 20;

function excerpt(value, budget) {
  if (estimateTokens(JSON.stringify(value)) <= budget) return value;
  // Preserve conclusions/corrections at the end as well as the initial topic.
  const chars = Array.from(value);
  let lo = 0, hi = chars.length, result = '';
  while (lo <= hi) {
    const n = Math.floor((lo + hi) / 2);
    const piece = chars.slice(0, Math.ceil(n / 2)).join('') + '…[中间节选省略]…' +
      chars.slice(chars.length - Math.floor(n / 2)).join('');
    if (estimateTokens(JSON.stringify(piece)) <= budget) {
      result = piece;
      lo = n + 1;
    } else hi = n - 1;
  }
  return result;
}

export function conversationContext(parent, load, command) {
  const routing = command.routing;
  const configs = !routing ? [command.config] : routing.mode === 'hybrid'
    ? [routing.edge, routing.cloud] : [routing[routing.mode]];
  // Leave room for source excerpts, tools and the current instructions.
  const current = {question: command.question};
  const remaining = sourceTokenBudget(configs, current);
  const textOnly = (command.reuseInputs ? parent.sourceMode : command.sourceMode || parent.sourceMode) === 'text';
  let budget = Math.floor(remaining * (textOnly ? .7 : .5));
  // Small text-only windows can still fit short conversations even when the
  // document reader's fixed 4096-token reserve consumes the whole allowance.
  if (textOnly && budget < 512) {
    const spare = Math.max(0, ...configs.map(config =>
      (Number(config?.contextWindowTokens) || 32768) - (Number(config?.maxTokens) || 4096)
      - 3072 - estimateTokens(current) * 3));
    budget = Math.max(budget, Math.min(512, spare));
  }
  const context = {turns: []};
  const seen = new Set();
  let run = parent;
  const candidates = [];
  while (run && !seen.has(run.id) && seen.size < HISTORY_DEPTH) {
    seen.add(run.id);
    const answer = run.answer || run.clarification || (run.draft?'[中断草稿，尚未核实] '+run.draft:'') || (!run.error && run.report) || '';
    if (['completed','partial','pending','cancelled'].includes(run.status) && answer.trim() && run.question)
      candidates.push({question: run.question, answer});
    const previous = command.media ? run.mediaParentId ?? run.parentRunId : run.parentRunId;
    if (!previous || seen.size === HISTORY_DEPTH) break;
    try { run = load(previous); } catch { break; }
    if (command.media && (!run?.media || JSON.stringify(run.selectedFiles) !== JSON.stringify(command.selectedFiles))) break;
    if (parent.conversationId && run?.conversationId && run.conversationId !== parent.conversationId) break;
  }
  if (parent.team) {
    const members = (parent.messages || []).filter(m => m.status === 'completed' && m.content);
    const share = Math.floor(budget / 3 / Math.max(1, members.length));
    context.discussion = members.map(({roleId, name, content}) =>
      ({roleId, name, content: excerpt(content, share)})).filter(m => m.content);
    budget -= estimateTokens(context.discussion);
  }
  // Reserve a short excerpt for older turns before spending the balance on
  // recent turns. Short answers release their unused share immediately.
  for (const [i, turn] of candidates.entries()) {
    const rest = candidates.length - i - 1;
    const allowance = budget - Math.min(rest * 384, Math.floor(budget / 3)) - 48;
    if (allowance < 64) break;
    const answerCost = estimateTokens(JSON.stringify(turn.answer));
    const question = excerpt(turn.question, Math.max(Math.floor(allowance / 3), allowance - answerCost));
    const answer = excerpt(turn.answer, allowance - estimateTokens(JSON.stringify(question)));
    if (!question || !answer) break;
    context.turns.unshift({question, answer});
    budget -= estimateTokens({question, answer}) + 16;
  }
  if (context.turns.length) context.question = context.turns.at(-1).question;
  return context;
}

// Keep history outside the untrusted document payload. Older callers may
// supply just one question/report pair instead of a turns array.
export function conversationMessages(previous) {
  if (!previous) return [];
  const turns = previous.turns?.length ? previous.turns : [previous];
  return turns.flatMap(({question, answer, report}) => question && (answer || report) ? [
    {role: 'user', content: question},
    {role: 'assistant', content: answer || report},
  ] : []);
}

// Only the local difficulty assessment needs this short preview. Generation
// still receives the full budgeted history as separate user/assistant messages.
export function routingHistory(previous) {
  if (!previous) return [];
  const turns = previous.turns?.length ? previous.turns : [previous];
  return turns.slice(-2).filter(turn => turn.question && (turn.answer || turn.report))
    .map(turn => ({question: excerpt(turn.question, 160), answer: excerpt(turn.answer || turn.report, 320)}));
}
