import copy
import unittest

from context_gate import regressions


def report():
    rows = []
    for i, group in enumerate(("zh", "en", "mixed")):
        rows.append(dict(id=str(i), inputSHA256=f"checksum{i}", group=group, split="test",
                         asrScore={"edits": 6, "referenceUnits": 50},
                         finalScore={"edits": 2, "referenceUnits": 50},
                         asrSeconds=0.25, reviewSeconds=0.7, audioSeconds=3, empty=False))
    return dict(formatVersion=1, mode="context-review", usesVAD=True, warmupSeconds=7, observations=rows)


class RegressionTests(unittest.TestCase):
    def test_regressions_cannot_be_hidden_by_improvement_in_another_language(self):
        baseline = report()
        candidate = copy.deepcopy(baseline)
        candidate["observations"][0]["finalScore"]["edits"] -= 1
        candidate["observations"][1]["finalScore"]["edits"] += 1
        failures = regressions(baseline, candidate)
        self.assertTrue(any("en" in failure and "edits" in failure for failure in failures))

    def test_different_context_or_missing_fixture_is_rejected(self):
        for alter in (lambda rows: rows.pop(), lambda rows: rows[0].update(inputSHA256="changed-history")):
            with self.subTest(alter=alter):
                baseline = report()
                candidate = copy.deepcopy(baseline)
                alter(candidate["observations"])
                with self.assertRaisesRegex(ValueError, "input"):
                    regressions(baseline, candidate)

    def test_checked_latency_captures_slow_review_even_if_asr_is_unchanged(self):
        baseline = report()
        candidate = copy.deepcopy(baseline)
        candidate["observations"][-1]["reviewSeconds"] = 1.2
        self.assertTrue(any("p95" in failure for failure in regressions(baseline, candidate, max_slowdown=0.15)))
        self.assertEqual(regressions(baseline, baseline, max_slowdown=0.15, p95_seconds=1.0), [])


if __name__ == "__main__":
    unittest.main()
