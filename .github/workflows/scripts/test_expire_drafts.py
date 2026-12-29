import runpy
import unittest
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace as Obj
from unittest.mock import patch

module = runpy.run_path(str(Path(__file__).with_name("expire-drafts.py")))
draft_action = module["draft_action"]
decide = module["decide"]
NOW = datetime(2026, 12, 29, tzinfo=UTC)
DAY = timedelta(days=1)
BOT = Obj(type="Bot", login="github-actions[bot]")
HUMAN = Obj(type="User", login="contributor")


def comment(user, days, body="reply"):
    time = NOW - days * DAY
    return Obj(user=user, body=body, updated_at=time, created_at=time)


class DraftExpiryTests(unittest.TestCase):
    def test_warning_and_close_boundaries(self):
        for age, warning, want in [(6, None, None), (7, None, "warn"), (13, 6, None), (14, 7, "close")]:
            with self.subTest(age=age):
                start = NOW - age * DAY
                comments = [] if warning is None else [comment(BOT, warning, "<!-- noctalia-draft-warning:head -->")]
                self.assertEqual(draft_action(NOW, start, "head", start, comments, []), want)

    def test_only_human_activity_or_new_head_resets_warning(self):
        start = NOW - 20 * DAY
        warning = comment(BOT, 8, "<!-- noctalia-draft-warning:head -->")
        for user, head, expected in [(BOT, "head", "close"), (HUMAN, "head", None), (BOT, "next", "warn")]:
            self.assertEqual(draft_action(NOW, start, head, start, [warning, comment(user, 1)], []), expected)

    def test_intake_grace_and_invitation(self):
        pr = Obj(state="open", draft=True, base=Obj(ref="main"), labels=[], created_at=NOW - 2 * DAY)
        with patch.dict(decide.__globals__, new_plugin=lambda base, pr: True):
            self.assertEqual(decide(pr, "base", NOW), "redirect")
            pr.created_at += timedelta(seconds=1)
            self.assertIsNone(decide(pr, "base", NOW))
            pr.created_at -= DAY
            for label in ("approved-new-plugin", "waiting-for-plugin-author"):
                pr.labels = [Obj(name=label)]
                self.assertIsNone(decide(pr, "base", NOW))
