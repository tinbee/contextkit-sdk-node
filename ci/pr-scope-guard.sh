#!/usr/bin/env bash
# Fails when a pull request carries commits of another open pull request against main.
# Copied by ci-toolkit: edit there, not here. Run by pr-checks.yml, which sets GH_TOKEN, REPO,
# PR (the number) and LABELS (a JSON array of label names).
#
# A stacked pull request that targets the branch below it passes. For a deliberate overlap, add
# the `stacked-pr` label (create it by hand).
set -euo pipefail

BASE=main
ESCAPE=stacked-pr

if printf '%s' "$LABELS" | jq -e --arg l "$ESCAPE" 'index($l)' >/dev/null; then
  echo "::notice::'${ESCAPE}' label present — overlap with another open PR is intentional here."
  exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh api --paginate "repos/$REPO/pulls/$PR/commits" --jq '.[].sha' | sort -u > "$work/mine.txt"
echo "This PR adds $(wc -l < "$work/mine.txt") commit(s)."

FAILED=0
# Every OTHER open PR targeting main.
gh api --paginate -X GET "repos/$REPO/pulls" -f state=open -f base="$BASE" \
  --jq ".[] | select(.number != $PR) | .number" > "$work/pulls.txt"
while IFS= read -r other; do
  gh api --paginate "repos/$REPO/pulls/$other/commits" --jq '.[].sha' | sort -u > "$work/other.txt"
  SHARED=$(comm -12 "$work/mine.txt" "$work/other.txt")
  if [ -n "$SHARED" ]; then
    FAILED=1
    COUNT=$(printf '%s\n' "$SHARED" | grep -c . || true)
    echo "::error::This PR shares $COUNT commit(s) with open PR #$other. Merging it would land that PR's still-under-review work on main."
    printf '%s\n' "$SHARED" | while read -r sha; do
      [ -n "$sha" ] && echo "  ${sha:0:9}  $(gh api "repos/$REPO/commits/$sha" --jq '.commit.message' | head -1)"
    done
    echo "  Fix: rebase this branch onto origin/main so it carries only its own commits"
    echo "       (git rebase --onto origin/main <last-shared-commit> $GITHUB_HEAD_REF),"
    echo "       or add the '${ESCAPE}' label if the overlap is deliberate."
  fi
done < "$work/pulls.txt"

if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
echo "No overlap with any other open PR."
