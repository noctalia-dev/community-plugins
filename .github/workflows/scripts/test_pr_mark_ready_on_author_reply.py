from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

SCRIPTS_DIR = Path(__file__).parent
sys.path.insert(0, str(SCRIPTS_DIR))

SPEC = importlib.util.spec_from_file_location(
    "pr_mark_ready_on_author_reply", SCRIPTS_DIR / "pr-mark-ready-on-author-reply.py"
)
assert SPEC is not None and SPEC.loader is not None
pr_mark_ready = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(pr_mark_ready)

import plugin_author


class FakeComment:
    def __init__(self, body: str):
        self.body = body


class FakePullRequest:
    def __init__(self, *, state: str = "open", draft: bool = True, comments: list[FakeComment] | None = None, number: int = 42):
        self.state = state
        self.draft = draft
        self.number = number
        self._comments = comments or []
        self.mark_ready_for_review = mock.Mock()
        self.labels = set()

    def get_labels(self):
        return [SimpleNamespace(name=name) for name in self.labels]

    def remove_from_labels(self, name):
        self.labels.remove(name)

    def get_issue_comments(self) -> list[FakeComment]:
        return self._comments


def marker_comment() -> FakeComment:
    return FakeComment(
        f"<!-- {pr_mark_ready.NOTIFY_MARKER} -->\nCC @tordex: this pull request was automatically moved to draft..."
    )


class MarkReadyTests(unittest.TestCase):
    def test_approval_is_bound_to_owner_and_head(self):
        def review(id, user, state, head):
            return SimpleNamespace(id=id, user=SimpleNamespace(login=user), state=state,
                                   commit_id=head, submitted_at=id)

        approved = review(1, "Owner", "APPROVED", "first")
        other = review(2, "contributor", "APPROVED", "next")
        self.assertTrue(pr_mark_ready.approval_state([approved, other], "owner", "first"))
        self.assertFalse(pr_mark_ready.approval_state([approved, other], "owner", "next"))
        revoked = review(3, "Owner", "CHANGES_REQUESTED", "first")
        self.assertFalse(pr_mark_ready.approval_state([approved, revoked], "owner", "first"))

    def test_author_reply_marks_pr_ready(self) -> None:
        pull_request = FakePullRequest(comments=[marker_comment()])
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            marked = pr_mark_ready.mark_ready(None, pull_request, "tordex")
        self.assertTrue(marked)
        pull_request.mark_ready_for_review.assert_called_once()

    def test_notification_comment_does_not_mark_pr_ready(self) -> None:
        pull_request = FakePullRequest(comments=[marker_comment()])
        pr_mark_ready.mark_ready(
            None,
            pull_request,
            "tordex",
            f"<!-- {pr_mark_ready.NOTIFY_MARKER} -->",
        )
        pull_request.mark_ready_for_review.assert_not_called()

    def test_enforcement_comment_does_not_mark_pr_ready(self) -> None:
        pull_request = FakePullRequest(comments=[marker_comment()])
        pr_mark_ready.mark_ready(
            None,
            pull_request,
            "tordex",
            pr_mark_ready.ENFORCEMENT_MARKER,
        )
        pull_request.mark_ready_for_review.assert_not_called()

    def test_non_author_comment_does_nothing(self) -> None:
        pull_request = FakePullRequest(comments=[marker_comment()])
        pull_request.labels.add("waiting-for-plugin-author")
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            marked = pr_mark_ready.mark_ready(None, pull_request, "someone-else")
        self.assertFalse(marked)
        pull_request.mark_ready_for_review.assert_not_called()
        self.assertEqual(pull_request.labels, {"waiting-for-plugin-author"})

    def test_without_notification_marker_does_nothing(self) -> None:
        # Draft created by the contributor themselves, not by the notification workflow.
        pull_request = FakePullRequest(comments=[FakeComment("regular comment")])
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            pr_mark_ready.mark_ready(None, pull_request, "tordex")
        pull_request.mark_ready_for_review.assert_not_called()

    def test_no_comments_at_all_does_nothing(self) -> None:
        pull_request = FakePullRequest(comments=[])
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            pr_mark_ready.mark_ready(None, pull_request, "tordex")
        pull_request.mark_ready_for_review.assert_not_called()

    def test_ready_pr_is_left_alone(self) -> None:
        pull_request = FakePullRequest(draft=False, comments=[marker_comment()])
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            pr_mark_ready.mark_ready(None, pull_request, "tordex")
        pull_request.mark_ready_for_review.assert_not_called()

    def test_closed_pr_is_left_alone(self) -> None:
        pull_request = FakePullRequest(state="closed", comments=[marker_comment()])
        with mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")):
            pr_mark_ready.mark_ready(None, pull_request, "tordex")
        pull_request.mark_ready_for_review.assert_not_called()

    def run_main(self, pull_request: FakePullRequest):
        env = {
            "GITHUB_TOKEN": "token",
            "REPOSITORY": "noctalia-dev/community-plugins",
            "PULL_REQUEST_NUMBER": "42",
            "COMMENT_AUTHOR": "tordex",
            "COMMENT_BODY": "Looks good to me.",
        }
        enforce = mock.Mock()
        pull_request.raw_data = {"number": 42, "draft": False}
        with (
            mock.patch.dict("os.environ", env, clear=True),
            mock.patch.object(pr_mark_ready, "Github") as github,
            mock.patch.object(plugin_author, "plugin_author", return_value=(1, "tordex")),
            mock.patch.object(pr_mark_ready.runpy, "run_path", return_value={"enforce": enforce}),
        ):
            github.return_value.get_repo.return_value.get_pull.return_value = pull_request
            self.assertEqual(pr_mark_ready.main([]), 0)
        return enforce

    def test_main_enforces_template_after_marking_ready(self) -> None:
        # Events from the built-in token trigger no workflows, so the ready_for_review
        # event cannot re-run enforce-pr-template.yml on its own.
        pull_request = FakePullRequest(comments=[marker_comment()])
        pull_request.labels.update(("waiting-for-plugin-author", "stale"))
        enforce = self.run_main(pull_request)
        self.assertEqual(pull_request.labels, set())
        enforce.assert_called_once_with({"pull_request": pull_request.raw_data}, "token")

    def test_main_clears_wait_on_already_ready_pr_without_reporting_marked(self) -> None:
        pull_request = FakePullRequest(draft=False, comments=[marker_comment()])
        pull_request.labels.update(("waiting-for-plugin-author", "stale"))
        enforce = self.run_main(pull_request)
        self.assertEqual(pull_request.labels, set())
        pull_request.mark_ready_for_review.assert_not_called()
        enforce.assert_not_called()


if __name__ == "__main__":
    unittest.main()
