"""Apply the bounded compatibility patch to the AMD395 demo, with backups.

Usage: python install.py <native demo directory>
Only exact known code anchors are accepted; no inference process is restarted here.
"""
from pathlib import Path
import datetime
import shutil
import sys


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError('Backend changed; expected one patch anchor: ' + old[:100])
    return text.replace(old, new, 1)


def patch_engine(s):
    s = replace_once(s, 'from dataclasses import dataclass', 'from dataclasses import dataclass, replace\nfrom vibe_sampling import sample_tokens, update_penalties')
    s = replace_once(s, '    prompts: tuple[str, ...] | None = None', '''    prompts: tuple[str, ...] | None = None
    top_k: int = 500
    alpha_presence: float = 0.
    alpha_frequency: float = 0.
    alpha_decay: float = .99
    pad_zero: bool = False
    chunk_size: int = 0''')
    a = s.index('    def sample(self, logits, settings, generator, *, uniform=None):')
    b = s.index('    def decoder(', a)
    s = s[:a] + '''    def sample(self, logits, settings, generator, *, uniform=None, penalties=None):
        return sample_tokens(self, logits, settings, generator, uniform=uniform, penalties=penalties)

    def prompt_ids(self, settings):
        ids = self.tokenizer.encode(settings.prompt)
        return (0, *ids) if settings.pad_zero else ids

''' + s[b:]
    s = s.replace('self.tokenizer.encode(settings.prompt)', 'self.prompt_ids(settings)')
    s = s.replace('        ids = self.prompt_ids(settings)\n        return (0, *ids)', '        ids = self.tokenizer.encode(settings.prompt)\n        return (0, *ids)', 1)
    s = replace_once(s, '        lanes = []\n        decoded', '''        penalties = torch.zeros((width, len(self.tokenizer.tokens)), device=self.device) if any(
            spec.alpha_presence or spec.alpha_frequency for spec, _ in requests) else None
        presence = torch.tensor([[spec.alpha_presence] for spec, _ in requests], device=self.device)
        frequency = torch.tensor([[spec.alpha_frequency] for spec, _ in requests], device=self.device)
        decay = torch.tensor([[spec.alpha_decay] for spec, _ in requests], device=self.device)
        lanes = []
        decoded''')
    s = replace_once(s, '            text = accept(item, token)\n            first[lane]', '''            if penalties is not None:
                penalties[lane, token] = settings.alpha_presence
            text = accept(item, token)
            first[lane]''')
    s = replace_once(s, 'greedy = all(settings.temperature == 0 or settings.top_p == 0 for settings, _ in requests)', 'greedy = penalties is None and all(settings.temperature == 0 or settings.top_p == 0 for settings, _ in requests)')
    s = replace_once(s, 'key = (settings.temperature, settings.top_p)', 'key = (settings.temperature, settings.top_p, settings.top_k)')
    s = replace_once(s, 'tokens = self.sample(logits, sample_groups[0][0], None, uniform=uniform)', 'tokens = self.sample(logits, sample_groups[0][0], None, uniform=uniform, penalties=penalties)')
    s = replace_once(s, 'uniform=uniform.index_select(0, indices))', 'uniform=uniform.index_select(0, indices),\n                                                 penalties=penalties.index_select(0, indices) if penalties is not None else None)')
    s = replace_once(s, '                selected = tokens.flatten().tolist()', '''                if penalties is not None:
                    update_penalties(penalties, tokens, presence, frequency, decay, torch)
                selected = tokens.flatten().tolist()''')
    s = replace_once(s, '                    if flush or item["reason"]:', '                    if (flush and (not item["request"][0].chunk_size or item["generated"] - item.get("last_sent", 1) >= item["request"][0].chunk_size)) or item["reason"]:')
    s = replace_once(s, '                        item["text"] = ""', '                        item["text"] = ""\n                        item["last_sent"] = item["generated"]')
    s = replace_once(s, '''Generation(prompt, 1, settings.max_tokens, settings.temperature, settings.top_p,
                                (settings.seed + lane) % (2**63) if settings.seed is not None else None)''', '''replace(settings, prompt=prompt, batch=1, prompts=None,
                                seed=(settings.seed + lane) % (2**63) if settings.seed is not None else None)''')
    s = replace_once(s, '        counts = [0] * batch', '''        penalties = self.torch.zeros((batch, len(self.tokenizer.tokens)), device=self.device) if (
            settings.alpha_presence or settings.alpha_frequency) else None
        counts = [0] * batch''')
    s = replace_once(s, '            active = 0\n            for lane, token', '''            if penalties is not None:
                update_penalties(penalties, tokens, settings.alpha_presence, settings.alpha_frequency, settings.alpha_decay, self.torch)
            active = 0
            for lane, token''')
    s = s.replace('self.sample(logits.expand(batch, -1), settings, rng)', 'self.sample(logits.expand(batch, -1), settings, rng, penalties=penalties)')
    s = s.replace('self.sample(forward(tokens), settings, rng)', 'self.sample(forward(tokens), settings, rng, penalties=penalties)')
    s = replace_once(s, 'if perf_counter() - last_update >= .125:', 'if (step % settings.chunk_size == 0) if settings.chunk_size else (perf_counter() - last_update >= .125):')
    return s


def patch_server(s):
    s = replace_once(s, 'real(body, "temperature", 1., 0., 2.), real(body, "top_p", .5, 0., 1.), seed)', '''real(body, "temperature", 1., 0., 2.), real(body, "top_p", .5, 0., 1.), seed,
                      top_k=integer(body, "top_k", 500, 0, 65536),
                      alpha_presence=real(body, "alpha_presence", 0., 0., 2.),
                      alpha_frequency=real(body, "alpha_frequency", 0., 0., 2.),
                      alpha_decay=real(body, "alpha_decay", .99, 0., 1.),
                      pad_zero=boolean(body, "pad_zero", False),
                      chunk_size=integer(body, "chunk_size", 0, 0, 2048))''')
    s = replace_once(s, '\ndef settings(body, prompt, batch, service):', '''
def boolean(body, name, default):
    value = body.get(name, default)
    if type(value) is not bool:
        raise ValueError(name + " must be boolean")
    return value


def settings(body, prompt, batch, service):''')
    s = replace_once(s, '    seed = None if body.get("seed")', '''    if "enable_think" in body and boolean(body, "enable_think", False):
        raise ValueError("Raw contents expects a preformatted prompt; use enable_think=false")
    seed = None if body.get("seed")''')
    s = replace_once(s, 'spec = settings(body, chat_prompt(body.get("messages")), 1, self.service)', '''contents = body.get("contents")
                if contents is not None:
                    if ("messages" in body or not isinstance(contents, list) or len(contents) != 1
                            or not isinstance(contents[0], str) or not contents[0].strip()):
                        raise ValueError("contents supports exactly one preformatted webpage prompt")
                    prompt = contents[0]
                else:
                    prompt = chat_prompt(body.get("messages"))
                spec = settings(body, prompt, 1, self.service)''')
    s = replace_once(s, 'api_key_required=bool(service.api_key)))', '''api_key_required=bool(service.api_key),
                                vibe_html=dict(version=1, contents=1, sampling="lightning-v1",
                                    parameters=["top_k", "alpha_presence", "alpha_frequency", "alpha_decay", "pad_zero", "chunk_size", "enable_think"])))''')
    return s


if __name__ == '__main__':
    target = Path(sys.argv[1]).resolve(strict=True)
    engine = target / 'engine.py'
    server = target / 'server.py'
    old_engine, old_server = engine.read_text(encoding='utf-8'), server.read_text(encoding='utf-8')
    if '"/v1/completions"' in old_server:
        print('New native completions service detected; preserved without changes:', target)
    elif 'from vibe_sampling import' in old_engine:
        print('Compatibility patch already installed:', target)
    else:
        new_engine, new_server = patch_engine(old_engine), patch_server(old_server)
        compile(new_engine, str(engine), 'exec')
        compile(new_server, str(server), 'exec')
        backup = target / ('vibe-backup-' + datetime.datetime.now().strftime('%Y%m%d-%H%M%S'))
        backup.mkdir()
        shutil.copy2(engine, backup / engine.name)
        shutil.copy2(server, backup / server.name)
        shutil.copy2(Path(__file__).with_name('vibe_sampling.py'), target / 'vibe_sampling.py')
        engine.write_text(new_engine, encoding='utf-8')
        server.write_text(new_server, encoding='utf-8')
        print('Installed; backup:', backup)
