import json
import pathlib
import tempfile
import time
import unittest

from mobile.server import learning_snapshot


class LearningStatusTests(unittest.TestCase):
    def test_partial_lines_and_non_operational_turns(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs = pathlib.Path(tmp) / 'logs'
            logs.mkdir()
            def log(name, records):
                (logs / (name + '.jsonl')).write_text('\n'.join(
                    json.dumps(row) if isinstance(row, dict) else row for row in records))
            end = int(time.time() * 1000)
            log('run_metrics', [dict(end_ms=end, session_key='agent:main:tutor-test'),
                                dict(end_ms=end, session_key='agent:main:explicit:eval_a'),
                                dict(end_ms=end, friction_score=1, stop_reasons=['error'])] * 7
                + ['{', 'null', dict(end_ms=end), dict(end_ms=1)])
            log('eval_history', [dict(mode='full', passed=10, total=11)]
                + [dict(mode='fast')] * 65 + [dict(mode='full', note=' Reverted after review', passed=3, total=10),
                                             dict(mode='full'), '{'])
            log('cleanup_receipts', ['{', dict(date='2026-01-15')])
            status = json.loads(learning_snapshot(tmp))
            self.assertEqual((status['evalPassed'], status['evalTotal']), (10, 11))
            self.assertEqual((status['totalRuns'], status['failedRuns'], status['cleanPercent']), (8, 7, 13))
            self.assertEqual(status['lastCleanupCount'], 1)
