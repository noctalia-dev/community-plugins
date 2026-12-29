import os
import runpy
import sys
from pathlib import Path

from github import Auth, Github, GithubException

import plugin_author

NOTIFY_MARKER = "noctalia-pr-author-notify:v1"
ENFORCEMENT_MARKER = "<!-- noctalia-pr-template-enforcement -->"


def has_notification_marker(pull_request) -> bool:
    """True when the notification workflow moved this pull request to draft.

    Only pull requests carrying our CC comment are un-drafted on author
    reply; drafts the contributor or anyone else created on their own are
    left alone.
    """
    for comment in pull_request.get_issue_comments():
        if NOTIFY_MARKER in (comment.body or ""):
            return True
    return False

def is_automation_comment(comment_body: str) -> bool:
    """True when the comment was created by a PR automation workflow."""
    return NOTIFY_MARKER in comment_body or ENFORCEMENT_MARKER in comment_body


def mark_ready(repo, pull_request, comment_author, comment_body: str = "") -> bool:
    """Mark a draft pull request ready for review once the plugin author replies.

    Returns True when the pull request was marked ready for review.
    """
    if is_automation_comment(comment_body):
        print("Automation comment cannot mark a pull request ready, returning!")
        return False
    if pull_request.state != "open":
        return False
    labels = {label.name for label in pull_request.get_labels()}
    if not pull_request.draft and "waiting-for-plugin-author" not in labels:
        return False

    if not has_notification_marker(pull_request):
        print("Pull request was not moved to draft by the author-notification workflow, returning!")
        return False

    plugin_count, author = plugin_author.plugin_author(repo, pull_request)

    if plugin_count != 1 or author is None:
        print("Could not determine the plugin author, returning!")
        return False

    if comment_author != author:
        print("Comment author is not the plugin author, returning!")
        return False

    if "waiting-for-plugin-author" in labels:
        for name in ("waiting-for-plugin-author", "stale"):
            if name not in labels:
                continue
            try:
                pull_request.remove_from_labels(name)
            except GithubException as error:
                if error.status != 404:
                    raise
    if not pull_request.draft:
        return False

    pull_request.mark_ready_for_review()
    print(f"Marked pull request #{pull_request.number} ready for review.")
    return True


def approval_state(reviews, author, head):
    """Return the most recent decisive owner review and whether it covers head."""
    latest = max(
        (r for r in reviews if r.user and r.user.login.casefold() == author.casefold()
         and r.submitted_at and r.state in {"APPROVED", "CHANGES_REQUESTED", "DISMISSED"}),
        key=lambda review: (review.submitted_at, review.id),
        default=None,
    )
    return latest is not None and latest.state == "APPROVED" and latest.commit_id == head


def reconcile_approval(repo, pr, *, new_head=False):
    if pr.state != "open" or pr.base.ref != "main" or not has_notification_marker(pr):
        return False
    count, author = plugin_author.plugin_author(repo, pr)
    if count != 1 or author is None or pr.user.login.casefold() == author.casefold():
        return False
    reviews = list(pr.get_reviews())
    head = pr.head.sha
    current = repo.get_pull(pr.number)
    if current.state != "open" or current.head.sha != head:
        return False
    if approval_state(reviews, author, head):
        return mark_ready(repo, current, author)
    if new_head and any(r.user and r.user.login.casefold() == author.casefold() and r.state == "APPROVED" for r in reviews):
        if not current.draft:
            current.convert_to_draft()
        if not any(label.name == "waiting-for-plugin-author" for label in current.labels):
            current.add_to_labels("waiting-for-plugin-author")
    return False


def main(argv: list[str]) -> int:
    token = os.environ.get("GITHUB_TOKEN", "")
    repo_name = os.environ.get("REPOSITORY", "")
    pull_request_number = os.environ.get("PULL_REQUEST_NUMBER", "")
    comment_author = os.environ.get("COMMENT_AUTHOR", "")
    comment_body = os.environ.get("COMMENT_BODY", "")

    event = os.environ.get("GITHUB_EVENT_NAME", "issue_comment")
    if event != "schedule" and not pull_request_number.isdigit():
        print("Pull Request number is not numeric!")
        return 1

    repo = Github(auth=Auth.Token(token)).get_repo(repo_name)
    if event == "schedule":
        candidates = (
            pr for pr in repo.get_pulls(state="open", base="main")
            if any(label.name == "waiting-for-plugin-author" for label in pr.labels)
        )
    else:
        candidates = (repo.get_pull(int(pull_request_number)),)

    for pr in candidates:
        if event == "issue_comment":
            marked = mark_ready(repo, pr, comment_author, comment_body)
        else:
            marked = reconcile_approval(repo, pr, new_head=event == "pull_request_target")
        if marked:
            # Actions caused by GITHUB_TOKEN do not trigger the normal template workflow.
            enforce = runpy.run_path(str(Path(__file__).with_name("enforce-pr-template.py")))["enforce"]
            enforce({"pull_request": repo.get_pull(pr.number).raw_data}, token)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
