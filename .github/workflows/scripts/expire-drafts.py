import os
import subprocess
from datetime import UTC, datetime, timedelta
from pathlib import Path

from github import Auth, Github

MARKER = "<!-- noctalia-draft-warning:"
WEEK = timedelta(days=7)
INVITATION_WINDOW = timedelta(days=2)
INTAKE = Path(__file__).with_name("check-plugin-intake.sh")


def is_bot(user):
    return user is None or user.type == "Bot" or user.login.endswith("[bot]")


def draft_action(now, created, head, last_commit, comments, reviews):
    warning = None
    activity = max(created, last_commit)
    for comment in comments:
        if not is_bot(comment.user):
            activity = max(activity, comment.updated_at)
        elif comment.user and comment.user.login == "github-actions[bot]":
            if (comment.body or "").startswith(f"{MARKER}{head} -->"):
                warning = max(warning or comment.created_at, comment.created_at)
    for review in reviews:
        if review.submitted_at and not is_bot(review.user):
            activity = max(activity, review.submitted_at)
    if now - activity < WEEK:
        return None
    if warning is None or warning < activity:
        return "warn"
    return "close" if now - warning >= WEEK else None


def new_plugin(base, pr):
    subprocess.run(["git", "fetch", "--no-tags", "origin", f"refs/pull/{pr.number}/head"], check=True)
    head = subprocess.check_output(["git", "rev-parse", "FETCH_HEAD"], text=True).strip()
    if head != pr.head.sha:
        raise RuntimeError(f"PR #{pr.number} changed during intake inspection")
    return bool(subprocess.check_output(["bash", str(INTAKE), base, head], text=True).strip())


def decide(pr, base, now):
    if pr.state != "open" or not pr.draft or pr.base.ref != "main":
        return None
    labels = {label.name for label in pr.labels}
    if "waiting-for-plugin-author" in labels:
        return None
    if now - pr.created_at < INVITATION_WINDOW:
        return None
    if "approved-new-plugin" not in labels and new_plugin(base, pr):
        return "redirect"
    if now - pr.created_at < WEEK:
        return None
    last_commit = pr.get_commits().reversed[0].commit.committer.date
    return draft_action(now, pr.created_at, pr.head.sha, last_commit, pr.get_issue_comments(), pr.get_reviews())


def main():
    repo = Github(auth=Auth.Token(os.environ["GITHUB_TOKEN"])).get_repo(os.environ["GITHUB_REPOSITORY"])
    dry_run = os.environ.get("DRY_RUN") == "true"
    now = datetime.now(UTC)
    base = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    for pr in repo.get_pulls(state="open", base="main"):
        try:
            action = decide(pr, base, now)
        except RuntimeError as error:
            print(error)
            continue
        if action is None:
            continue
        current = repo.get_pull(pr.number)
        if (current.state != "open" or not current.draft or current.base.ref != "main"
                or current.head.sha != pr.head.sha or current.updated_at != pr.updated_at
                or {label.name for label in current.labels} != {label.name for label in pr.labels}):
            continue
        if action == "redirect" and repo.get_branch("main").commit.sha != base:
            continue
        print(f"#{pr.number}: {action}")
        if dry_run:
            continue
        if action == "warn":
            current.create_issue_comment(
                f"{MARKER}{pr.head.sha} -->\n"
                "This draft has had no activity for seven days. Push or reply within seven more days to keep it open."
            )
            continue
        current.edit(state="closed")
        if action == "redirect":
            current.create_issue_comment(
                "This repository accepts fixes and updates to existing plugins. Please propose new plugins in "
                f"[Plugin Ideas](https://github.com/{repo.full_name}/discussions/categories/plugin-ideas) and wait "
                "for a maintainer invitation, or publish your plugin in your own repository as a separate source."
            )
        else:
            current.create_issue_comment(
                "Closing this inactive draft. Reply here when you are ready to continue and we can reopen it."
            )


if __name__ == "__main__":
    main()
