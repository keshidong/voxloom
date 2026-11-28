import json
import unittest

from context_corpus import CORPUS, eligible, link_history


class ConversationTests(unittest.TestCase):
    def test_history_contains_only_completed_utterances_from_the_same_recording(self):
        def turn(identifier, start, duration, **overrides):
            return dict(id=identifier, split="test", speaker=3, session=1, topic="work",
                        start_ms=start, end_ms=start + duration, reference="some text") | overrides

        rows = [turn("target", 300, 100), turn("future", 400, 10), turn("early", 10, 100),
                turn("overlap", 150, 200), turn("last", 180, 120),
                turn("other-session", 30, 10, session=2), turn("other-topic", 30, 10, topic="school"),
                turn("other-speaker", 30, 10, speaker=4), turn("other-split", 30, 10, split="train"),
                turn("unknown", 220, 10, reference="[UNK]")]
        linked = {row["id"]: row["history"] for row in link_history(rows)}
        self.assertEqual(linked["target"], ["early", "last"])
        self.assertEqual(linked["early"], [])

    def test_pinned_fixture_history_and_coverage(self):
        with (CORPUS / "index.jsonl").open(encoding="utf-8") as source:
            rows = list(map(json.loads, source))
        self.assertEqual(len(rows), 12314)
        self.assertEqual(sum(map(eligible, rows)), 12223)
        histories = {row["id"]: row["history"] for row in rows}
        self.assertEqual(len(histories), len(rows))
        self.assertEqual({row["id"]: row["history"] for row in link_history(rows)}, histories)
        subset = (CORPUS / "smoke-ids.txt").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(set(subset)), 54)
        self.assertTrue(all(identifier.startswith("test-") and histories[identifier] for identifier in subset))


if __name__ == "__main__":
    unittest.main()
