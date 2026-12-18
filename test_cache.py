import io
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import cache


def request(**fields):
    message = dict(role='assistant', provider='anthropic', timestamp=1000000,
                   usage=dict(input=100, cacheRead=800, cacheWrite=100,
                              cost=dict(input=.01, cacheRead=.008, cacheWrite=.02),
                              cttl=dict(ephemeral1h=100)))
    message.update(fields)
    return message


def line(message):
    return json.dumps(dict(type='message', message=message)).encode() + b'\n'


class CacheTests(unittest.TestCase):
    def test_net_savings_include_write_premium_and_never_return_content(self):
        private = 'someone@example.invalid'
        message = request(model=private, content=[dict(type='text', text=private)], credentialId=123456)
        result = cache.summary(message, 1000)
        self.assertEqual(result['fraction'], .8)
        self.assertIn('$0.0620 saved', result['rows'][2]['text'])
        self.assertNotIn(private, json.dumps(result))
        self.assertNotIn('123456', json.dumps(result))
        message['usage']['cacheRead'] = 0
        message['usage']['cost']['cacheRead'] = 0
        self.assertIn('$0.0100 extra', cache.summary(message, 1000)['rows'][2]['text'])

    def test_missing_prices_do_not_imply_free_reads(self):
        for usage in (dict(input=0, cacheRead=40, cacheWrite=10),
                      dict(input=10, cacheRead=30, cacheWrite=10, cost={'input': .01, 'cacheRead': 0}),
                      dict(input=10, cacheRead=30, cacheWrite=10, cost={'input': float('inf')})):
            result = cache.summary(request(usage=usage, provider='other'), 9000)
            self.assertGreater(result['fraction'], 0)
            self.assertNotIn('$', json.dumps(result))
            self.assertNotIn('warning', result)

    def test_invalid_or_missing_counts_are_not_cache_misses(self):
        for value in (-1, None, True, '2', .5):
            self.assertFalse(cache.summary(request(usage=dict(input=1, cacheRead=value, cacheWrite=0)), 1000))
        self.assertFalse(cache.summary(request(usage=dict(input=0, cacheRead=0, cacheWrite=0)), 1000))
        self.assertFalse(cache.summary(request(usage=dict(tokensMissing=True, input=1, cacheRead=1, cacheWrite=0)), 1000))
        cold = cache.summary(request(usage=dict(input=500, cacheRead=0, cacheWrite=0)), 9000)
        self.assertEqual(cold['fraction'], 0)
        self.assertNotIn('warning', cold)

    def test_expiry_tracks_earliest_reported_write_and_provider_semantics(self):
        message = request()
        self.assertNotIn('warning', cache.summary(message, 1300))
        self.assertEqual(cache.summary(message, 4540)['warning'], 'May expire soon')
        message['usage']['cttl'] = dict(ephemeral1h=70, ephemeral5m=30)
        self.assertEqual(cache.summary(message, 1300)['warning'], 'May have expired')
        del message['usage']['cttl']
        self.assertEqual(cache.summary(message, 1240)['warning'], 'May expire soon')
        message.update(provider='openai', model='gpt-6.3-astra')
        self.assertNotIn('warning', cache.summary(message, 1300))
        self.assertEqual(cache.summary(message, 2770)['warning'], 'May expire soon')
        message['provider'] = 'openai-codex'
        self.assertNotIn('warning', cache.summary(message, 99999))

    def test_tail_skips_partial_append_and_does_not_resurrect_old_usage(self):
        first, second = line(request()), line(request(usage=None))
        self.assertEqual(cache.latest(io.BytesIO(first + second[:-5])), request())
        self.assertFalse(cache.summary(cache.latest(io.BytesIO(first + second)), 1000))
        huge = line(dict(role='toolResult', content='x' * cache.TAIL))
        self.assertIsNone(cache.latest(io.BytesIO(first + huge)))
        self.assertEqual(cache.latest(io.BytesIO(huge + first)), request())

    def test_uses_only_the_selected_live_local_pane(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / 'conversation.jsonl'
            path.write_bytes(line(request()))
            pane = dict(pane=17, omp_session_file=str(path))
            with patch.object(cache, 'tern_cli', return_value={'panes': [pane]}):
                self.assertFalse(cache.main(18))
                self.assertEqual(cache.main(17)['fraction'], .8)
                pane['identity'] = dict(hops=[dict(method='ssh')])
                self.assertFalse(cache.main(17))
