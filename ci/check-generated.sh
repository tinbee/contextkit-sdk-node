#!/usr/bin/env bash
# usage: check-generated.sh <path>... -- <command>...
# Fails if the command changes anything under the paths. Compares before with after,
# so uncommitted work of your own does not count against it.
set -euo pipefail

paths=()
while [ "$1" != -- ]; do
  paths+=("$1")
  shift
done
shift

state() {
  git status --porcelain --untracked-files=all -- "${paths[@]}"
  git diff HEAD -- "${paths[@]}"
  git ls-files --others --exclude-standard -z -- "${paths[@]}" | xargs -0 shasum
}

before=$(state)
"$@"
after=$(state)
if [ "$before" != "$after" ]; then
  echo "generated files are stale: regenerate and commit" >&2
  git status --short -- "${paths[@]}" >&2
  exit 1
fi
