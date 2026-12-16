// Generation success and document coverage answer different questions. Failed
// members or delivery errors still prevent a team from being marked complete.
export function teamGenerationComplete(run) {
  return Boolean(run.team && !["partial","failed","cancelled"].includes(run.htmlGeneration?.status) && !run.error && Array.isArray(run.messages) && run.messages.length &&
    run.messages.every(message => message.status === 'completed') &&
    run.messages.some(message => message.final === true && message.status === 'completed'));
}

export function savedGenerationStatus(run) {
  return run.status === 'partial' && teamGenerationComplete(run) ? 'completed' : run.status;
}
