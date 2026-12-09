import importlib.util
from pathlib import Path
import sys
import unittest
import contextlib

sys.path.insert(0, str(Path(__file__).parent))
from vibe_sampling import sample_tokens, update_penalties


class SamplingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import torch
        from types import SimpleNamespace
        cls.torch = torch
        cls.engine = SimpleNamespace(torch=torch, tokenizer=SimpleNamespace(tokens=list(range(4))), device='cpu')
        cls.options = SimpleNamespace(temperature=1., top_p=1., top_k=1)

    def test_top_k_and_greedy_use_penalized_logits(self):
        torch = self.torch
        logits = torch.tensor([[0., 5., 4., 1.]])
        self.assertEqual(sample_tokens(self.engine, logits, self.options, None).item(), 1)
        self.assertEqual(sample_tokens(self.engine, logits, self.options, None, penalties=torch.tensor([[0., 3., 0., 0.]])).item(), 2)

    def test_v1_penalty_decay_and_first_presence_then_frequency(self):
        torch = self.torch
        penalties = torch.zeros((2, 4))
        update_penalties(penalties, torch.tensor([[1], [2]]), 1., .1, .99, torch)
        self.assertEqual(penalties[0, 1].item(), 1.)
        self.assertEqual(penalties[1, 2].item(), 1.)
        update_penalties(penalties, torch.tensor([[1], [3]]), 1., .1, .99, torch)
        self.assertAlmostEqual(penalties[0, 1].item(), 1.09, places=5)
        self.assertAlmostEqual(penalties[1, 2].item(), .99, places=5)
        self.assertEqual(penalties[1, 3].item(), 1.)
        self.assertEqual(penalties[0, 2].item(), 0.)

    def test_mixed_lane_penalties_are_independent(self):
        torch = self.torch
        penalties = torch.zeros((2, 4))
        update_penalties(penalties, torch.tensor([[1], [1]]), torch.tensor([[1.], [0.]]), torch.tensor([[.1], [0.]]), torch.tensor([[.99], [1.]]), torch)
        self.assertEqual(penalties[0, 1].item(), 1.)
        self.assertEqual(penalties[1, 1].item(), 0.)

    def test_installed_native_generator_and_group_keep_penalties_per_lane(self):
        # Optional installed-backend integration, with CPU tensors and no checkpoint load.
        import os
        target = os.environ.get('RWKV_COMPAT_TEST_TARGET')
        if not target:
            self.skipTest('set RWKV_COMPAT_TEST_TARGET for installed-backend integration')
        sys.path.insert(0, target)
        spec = importlib.util.spec_from_file_location('vibe_sampling', Path(target) / 'vibe_sampling.py')
        deployed = importlib.util.module_from_spec(spec)
        sys.modules['vibe_sampling'] = deployed
        spec.loader.exec_module(deployed)
        import engine as native
        from types import SimpleNamespace
        from threading import Event
        torch = self.torch
        e = native.Engine.__new__(native.Engine)
        e.torch, e.device, e.prompt_limit, e.delta_floor = torch, 'cpu', 32768, 9999
        e.penalty_scorer = None
        e.tokenizer = SimpleNamespace(tokens={0:b'',1:b'a',2:b'b',3:b'c'}, encode=lambda text:(1,))
        def state(width):
            return [torch.zeros((1,1,width,1)),torch.zeros((1,width,1,1,1))]
        e.model = SimpleNamespace(zero_state=state)
        e.prefill = lambda ids, stop, metrics: (torch.tensor([[0.,3.,2.5,2.]]),state(1),False)
        e.decoder = lambda width, initial: (contextlib.nullcontext(), lambda _: torch.tensor([[0.,3.,2.5,2.]]).expand(width,-1))
        enhanced = native.Generation('test',1,3,0.,1.,None,top_k=1,alpha_presence=2.,alpha_frequency=.1,alpha_decay=.99,chunk_size=128,pad_zero=True)
        plain = native.Generation('test',1,3,0.,1.,None)
        self.assertEqual(e.prompt_ids(enhanced),(0,1))
        self.assertEqual(e.prompt_ids(plain),(1,))
        text = ''.join(row[1] for event in e.generate(enhanced,Event()) for row in event['rows'])
        self.assertEqual(text,'abc')
        texts = ['', '']
        for lane, event in e.generate_group([(enhanced,Event()),(plain,Event())]):
            for row in event['rows']:
                texts[lane] += row[1]
        self.assertEqual(texts,['abc','aaa'])
        import server
        parse_settings = server.completion_settings if hasattr(server, "completion_settings") else lambda body, service: server.settings(body, "raw", 1, service)
        parsed=parse_settings(dict(prompt="raw",top_k=60,alpha_presence=1.,alpha_frequency=.1,alpha_decay=.99,pad_zero=True,chunk_size=128,enable_think=False,max_tokens=20000),SimpleNamespace(max_tokens=33000,max_batch=256))
        self.assertEqual((parsed.top_k,parsed.chunk_size,parsed.pad_zero),(60,128,True))
        with self.assertRaises(ValueError):
            parse_settings(dict(prompt='raw',top_k=-1),SimpleNamespace(max_tokens=33000,max_batch=256))
        if hasattr(deployed, 'GradioPenaltyState'):
            settings = deployed.GradioPenaltySettings(1., .1, .99)
            penalty = deployed.GradioPenaltyState(torch.zeros((2,4)),2,4,settings)
            penalty.record(torch.tensor([[1],[2]]))
            scores = penalty.adjust(torch.zeros((2,4)))
            self.assertAlmostEqual(scores[0,1].item(), -1.1, places=5)
            self.assertEqual(scores[0,2].item(), 0.)
            self.assertEqual(scores[1,1].item(), 0.)
            self.assertAlmostEqual(scores[1,2].item(), -1.1, places=5)


if __name__ == '__main__':
    unittest.main()
