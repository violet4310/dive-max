"""The offline judge must not repair incomplete, stale or ambiguous records."""
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from score import score


def rows(task, events, trial=1, start=90):
    return [dict(suite="desk-v1", layout="A", trial=trial, task=task, seq=i+1, hint=False, wall=t,
                 uptime=t+100, event=event, phase=state, choice=choice)
            for i, (t, event, state, choice) in enumerate([(start, "ready", "ready", ""), *events])]


def judge(data, **kwargs):
    return score(map(json.dumps, data), 100, 108, **kwargs)


class Judge(unittest.TestCase):
    def test_partial_and_late(self):
        self.assertEqual(judge(rows(1, []))["result"], "incomplete")
        data = rows(3, [(200, "button", "moved", "月光"), (45101, "button", "passed", "海风")])
        self.assertEqual(judge(data)["firstButtonMS"], 100)
        self.assertIsNone(judge(data)["completeMS"])
        self.assertEqual(judge(rows(1, [(45100, "button", "passed", "松林")]))["completeMS"], 45000)

    def test_automatic_retry_only_with_explicit_receipt(self):
        a = rows(3, [(160, "button", "moved", "月光"), (214, "button", "failed", "星光")])
        b = rows(3, [(300, "button", "moved", "月光"), (355, "button", "passed", "海风")], 2, 270)
        self.assertEqual(judge(a+b)["result"], "wrong")
        result = judge(a+b, attempts=2)
        self.assertEqual((result["result"], result["firstButtonMS"], result["completeMS"]), ("recovered", 60, 255))
        self.assertEqual(result["events"][2], dict(ms=170, event="retry"))
        for data in [a, a[:-1]+b, a+rows(1, [], 2, 250), a+rows(3, [], 3, 250)]:
            with self.assertRaises(ValueError):
                judge(data, attempts=2)

    def test_edit_is_optional_but_verification_is_required(self):
        selected = (940, "button", "passed", "核对")
        with_typing = judge(rows(5, [(120, "background", "ready", ""), (700, "edited", "ready", ""), selected]))
        direct = judge(rows(5, [selected]), review_ms=440)
        self.assertEqual((with_typing["firstActionMS"], direct["firstActionMS"]), (600, 840))
        self.assertEqual((with_typing["completeMS"], direct["completeMS"]), (840, 840))
        self.assertEqual(judge(rows(5, [(940, "button", "failed", "核对")]))["result"], "wrong")
        with self.assertRaises(ValueError):
            judge(rows(5, [selected]), review_ms=841)

    def test_malformed_receipts_and_clock_jumps(self):
        for override in [dict(wall=99), dict(hint=True), dict(seq=4), dict(choice="云海"),
                         dict(uptime=150), dict(wall=390), dict(layout="B"), dict(phase="waiting"),
                         dict(task=True), dict(trial=0), dict(event="wrong"), dict(event="edited")]:
            data = rows(1, [(285, "button", "passed", "松林")])
            data[-1].update(override)
            with self.assertRaises(ValueError, msg=repr(override)):
                judge(data)

    def test_reveal_cannot_be_bypassed(self):
        a = (130, "button", "waiting", "展开选项")
        b = (990, "reveal", "visible", "")
        c = (1110, "button", "passed", "蓝调")
        self.assertEqual(judge(rows(4, [a, b, c]))["completeMS"], 1010)
        for bad in [[a, c], [a, (800, *b[1:]), c], [a, b, b, c], [a, b, c, c]]:
            with self.assertRaises(ValueError):
                judge(rows(4, bad))

    def test_layout_selects_the_actual_chart_maximum(self):
        data = rows(6, [(850, "button", "passed", "北区")])
        with self.assertRaises(ValueError):
            judge(data)
        for item in data:
            item["layout"] = "B"
        self.assertEqual(judge(data)["result"], "pass")


if __name__ == "__main__":
    unittest.main()
