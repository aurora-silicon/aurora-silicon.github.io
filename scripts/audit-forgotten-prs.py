#!/usr/bin/env python3
"""Audit open pull requests across a GitHub organization for forgotten PRs:
approved, all checks green, older than N days (default 3), and still unmerged.

Uses GitHub's GraphQL search API via GITHUB_TOKEN (or `gh auth token` locally).
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

QUERY = """
query($q: String!, $cursor: String) {
  search(query: $q, type: ISSUE, first: 25, after: $cursor) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on PullRequest {
        number
        title
        url
        isDraft
        createdAt
        mergeable
        reviewDecision
        repository {
          name
          isArchived
        }
        latestReviews(first: 20) {
          nodes {
            state
            submittedAt
          }
        }
        commits(last: 1) {
          nodes {
            commit {
              oid
              statusCheckRollup {
                state
              }
            }
          }
        }
      }
    }
  }
}
"""


def get_token() -> str:
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        return token.strip()
    return subprocess.check_output(["gh", "auth", "token"], text=True).strip()


def graphql(token: str, query: str, variables: dict) -> dict:
    body = json.dumps({"query": query, "variables": variables}).encode()
    last_err: Exception | None = None
    for attempt in range(4):
        req = urllib.request.Request(
            "https://api.github.com/graphql",
            data=body,
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
                "User-Agent": "aurora-forgotten-pr-audit",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                data = json.loads(resp.read().decode())
            if data.get("errors"):
                raise RuntimeError(f"GraphQL errors: {data['errors']}")
            return data["data"]
        except urllib.error.HTTPError as e:
            last_err = e
            if e.code in (500, 502, 503, 504) and attempt < 3:
                time.sleep(2**attempt)
                continue
            raise
    raise last_err  # pragma: no cover


def parse_iso(ts: str) -> dt.datetime:
    return dt.datetime.fromisoformat(ts.replace("Z", "+00:00"))


def is_approved_and_green(pr: dict) -> tuple[bool, dt.datetime | None]:
    if not pr or pr.get("isDraft"):
        return False, None
    repo = pr.get("repository") or {}
    if repo.get("isArchived"):
        return False, None
    reviews = (pr.get("latestReviews") or {}).get("nodes") or []
    if any(r.get("state") == "CHANGES_REQUESTED" for r in reviews):
        return False, None
    approvals = [parse_iso(r["submittedAt"]) for r in reviews if r.get("state") == "APPROVED" and r.get("submittedAt")]
    if pr.get("reviewDecision") != "APPROVED" and not approvals:
        return False, None
    commits = (pr.get("commits") or {}).get("nodes") or []
    if not commits:
        return False, None
    rollup = commits[-1]["commit"].get("statusCheckRollup")
    if not rollup or rollup.get("state") != "SUCCESS":
        return False, None
    latest_approval = max(approvals) if approvals else parse_iso(pr["createdAt"])
    return True, latest_approval


def collect_forgotten(org: str, min_days: float, token: str, now: dt.datetime | None = None) -> tuple[int, list[dict]]:
    now = now or dt.datetime.now(dt.timezone.utc)
    cutoff = dt.timedelta(days=min_days)
    cutoff_iso = (now - cutoff).strftime("%Y-%m-%dT%H:%M:%SZ")
    search_q = f"org:{org} is:pr is:open draft:false review:approved created:<={cutoff_iso}"
    cursor = None
    scanned = 0
    found: list[dict] = []

    while True:
        data = graphql(token, QUERY, {"q": search_q, "cursor": cursor})
        search = data["search"]
        for pr in search["nodes"]:
            if not pr:
                continue
            scanned += 1
            ok, approved_at = is_approved_and_green(pr)
            if not ok or approved_at is None:
                continue
            created_at = parse_iso(pr["createdAt"])
            age = now - created_at
            approved_age = now - approved_at
            if age >= cutoff and approved_age >= cutoff:
                found.append({
                    "repo": pr["repository"]["name"],
                    "number": pr["number"],
                    "title": pr["title"],
                    "url": pr["url"],
                    "mergeable": pr.get("mergeable", "UNKNOWN"),
                    "age_days": round(age.total_seconds() / 86400.0, 1),
                    "approved_days": round(approved_age.total_seconds() / 86400.0, 1),
                })
        if not search["pageInfo"]["hasNextPage"]:
            break
        cursor = search["pageInfo"]["endCursor"]

    found.sort(key=lambda r: (-r["approved_days"], r["repo"], r["number"]))
    return scanned, found


def render_markdown(org: str, min_days: float, scanned: int, found: list[dict]) -> str:
    now_str = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    lines = [
        f"## Forgotten PR audit — `{org}` ({now_str})",
        "",
        f"Checked **{scanned}** open, non-draft, approved PRs across `{org}` for PRs that are **CI green** and **older than {min_days:g} days**.",
        "",
    ]
    if not found:
        lines.append("None found.")
        return "\n".join(lines) + "\n"
    lines.append(f"Found **{len(found)}** forgotten PR(s):")
    lines.append("")
    lines.append("| Repository | PR | Title | Age (d) | Approved (d) | Mergeable |")
    lines.append("|---|---|---|---:|---:|---|")
    for item in found:
        title = item["title"].replace("|", "\\|")
        lines.append(
            f"| `{item['repo']}` | [#{item['number']}]({item['url']}) | {title} | "
            f"{item['age_days']} | {item['approved_days']} | `{item['mergeable']}` |"
        )
    return "\n".join(lines) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--org", default="aurora-silicon")
    ap.add_argument("--days", type=float, default=3.0)
    ap.add_argument("--fail-on-found", action="store_true")
    args = ap.parse_args()

    token = get_token()
    scanned, found = collect_forgotten(args.org, args.days, token)
    md = render_markdown(args.org, args.days, scanned, found)
    sys.stdout.write(md)

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as f:
            f.write(md)

    if args.fail_on_found and found:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
