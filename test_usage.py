from datetime import datetime
import json
import unittest

import usage


class UsageTests(unittest.TestCase):
    def test_no_account_data_or_free_form_labels(self):
        private = 'private@example.invalid'
        window = dict(id=private, label=private, durationMs=18000000,
                      resetsAt=int(datetime(2030, 12, 18, 16, 30).timestamp() * 1000), resetLabel=private)
        limit = dict(id=private, label=private, scope=dict(tier=private), window=window,
                     amount=dict(unit='percent', remainingFraction=.62))
        report = dict(provider='openai-codex', metadata=dict(email=private, credentialId=12345), limits=[limit])
        spent = dict(limit, amount=dict(unit=private, used=150, limit=100), notes=[private])
        result = usage.rows(dict(reports=[report, dict(report, provider=private, limits=[spent])]))
        self.assertEqual(result[0]['fraction'], 0)
        self.assertEqual(result[1], dict(label='Codex · 5h', text='62% left · resets Dec 18 16:30', fraction=.62))
        self.assertNotIn(private, json.dumps(result))
        self.assertNotIn('12345', json.dumps(result))

    def test_tightest_first_and_no_invented_capacity(self):
        first = dict(provider='anthropic', limits=[
            dict(amount=dict(unit='requests', limit=120, used=90)),
            dict(amount=dict(unit='tokens', remaining=80)),
        ])
        second = dict(provider='anthropic', limits=[
            dict(amount=dict(unit='percent', usedFraction=.999)),
            dict(amount={}, status='exhausted'),
        ])
        rows = usage.rows(dict(reports=[first, second]))
        self.assertEqual([row['label'] for row in rows], ['Anthropic 2'] * 2 + ['Anthropic 1'] * 2)
        self.assertEqual(rows[0]['fraction'], 0)
        self.assertEqual(rows[0]['text'], '0% left')
        self.assertEqual(rows[1]['text'], '<1% left')
        self.assertEqual(rows[2]['text'], '25% left · 30/120 requests')
        self.assertEqual(rows[3]['text'], '80 tokens left')
        self.assertNotIn('fraction', rows[3])

    def test_empty_vs_invalid_reports(self):
        self.assertEqual(usage.rows({'reports': []}), [])
        missing = dict(provider='anthropic', email='private@example.invalid')
        self.assertEqual(usage.rows(dict(reports=[], accountsWithoutUsage=[missing])),
                         [dict(label='Anthropic', text='Usage unavailable')])
        with self.assertRaises(ValueError):
            usage.rows({'reports': {}})
