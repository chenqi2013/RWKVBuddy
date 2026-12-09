"""Sampling compatibility for rwkv-vibe-code's V1 webpage preset.

Penalty recurrence follows rwkv_lightning infer/rwkv_batch/hip/sampling.hip:
p_next = p * alpha_decay + (alpha_presence if selected p == 0 else alpha_frequency).
The native model/qualified HIP kernels remain unchanged.
"""

def sample_tokens(engine, logits, settings, generator, *, uniform=None, penalties=None):
    torch = engine.torch
    logits = logits[:, :len(engine.tokenizer.tokens)]
    if penalties is not None:
        logits = logits.float() - penalties
    if settings.temperature == 0 or settings.top_p == 0:
        return logits.argmax(dim=-1, keepdim=True)
    limit = min(settings.top_k or logits.size(-1), logits.size(-1))
    values, indices = logits.topk(limit, sorted=True)
    scores = (values.float() - values[:, :1].float()) / settings.temperature
    cdf = scores.softmax(dim=-1).cumsum(dim=-1)
    cutoff = (cdf < settings.top_p).sum(dim=-1, keepdim=True).clamp_max_(cdf.size(-1) - 1)
    mass = cdf.gather(1, cutoff)
    if uniform is None:
        uniform = torch.rand(mass.shape, device=engine.device, generator=generator)
    selected = (cdf <= mass * uniform).sum(dim=-1, keepdim=True).minimum(cutoff)
    return indices.gather(1, selected)


def update_penalties(penalties, tokens, presence, frequency, decay, torch):
    previous = penalties.gather(1, tokens)
    increment = torch.where(previous == 0, presence, frequency)
    penalties.mul_(decay)
    penalties.scatter_add_(1, tokens, increment)
