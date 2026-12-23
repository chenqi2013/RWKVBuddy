// Generation success and document coverage answer different questions. Failed
// members or delivery errors still prevent a team from being marked complete.
export function teamGenerationComplete(run) {
  return Boolean(run.team && !["partial","failed","cancelled"].includes(run.htmlGeneration?.status) && !run.error && Array.isArray(run.messages) && run.messages.length &&
    run.messages.every(message => message.status === 'completed') &&
    run.messages.some(message => message.final === true && message.status === 'completed'));
}

export function savedGenerationStatus(run) {
  if (run.status !== 'partial' || run.error || run.failedFiles?.length || run.media ||
      ['partial','failed','cancelled','running','skipped'].includes(run.htmlGeneration?.status)) return run.status;
  if (run.team) return teamGenerationComplete(run) ? 'completed' : run.status;
  // Only reinterpret older runs whose incomplete status was caused by input
  // coverage. Never change their stored answer, file list or snapshot.
  const limited = run.coverage?.partial || run.attachments?.some(item=>item.status==='rejected'||item.partial);
  return limited && run.answer?.trim() ? 'completed' : run.status;
}
