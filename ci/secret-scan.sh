#!/usr/bin/env bash
# TruffleHog over the commits a change adds. Copied by ci-toolkit: edit there, not here.
#
#   secret-scan.sh <base> <head>   commits in <head> that <base> does not have
#   secret-scan.sh --all           the whole history of every branch
#
# Exit: 0 clean, 1 a secret was found, 3 could not run.
# Fails on a secret that works, or one that could not be checked. To check one, TruffleHog
# sends it to its own provider. Under vendor/ and node_modules/ only a working one fails.
# For a false positive, add `trufflehog:ignore` on that line.
set -euo pipefail

IMAGE=trufflesecurity/trufflehog@sha256:9c7a8325d43a4af2960d3f21d61a08981d8a1bf0542e007efa2e47097e386452 # 3.100.1

die() {
  echo "secret-scan: $*" >&2
  exit 3
}

case "${1:-}" in
  --all) range=() ;;
  "") die "usage: secret-scan.sh <base> <head> | --all" ;;
  *)
    [ $# -eq 2 ] || die "usage: secret-scan.sh <base> <head>"
    head="$(git rev-parse --verify "$2^{commit}")" || die "not a commit: $2"
    base="$(git merge-base "$1" "$head")" || die "no merge base between $1 and $2"
    [ "$base" != "$head" ] || exit 0
    range=("--since-commit=$base" "--branch=$head")
    ;;
esac

gitdir="$(cd "$(git rev-parse --git-common-dir)" && pwd)"
out="$(mktemp)"
trap 'rm -f "$out" "$out.log"' EXIT
rc=0
docker run --rm -v "$gitdir:/repo/.git:ro" "$IMAGE" git file:///repo ${range[@]+"${range[@]}"} \
  --results=verified,unknown --fail --fail-on-scan-errors --no-update --json \
  >"$out" 2>"$out.log" || rc=$?

[ "$rc" = 0 ] || [ "$rc" = 183 ] || {
  tail -5 "$out.log" >&2
  die "TruffleHog did not finish (exit $rc)"
}

# Where it is, never what it is: this output ends up in logs. Bundled third-party code is
# full of example URLs, so there only a secret that works counts.
found="$(jq -r 'select(.DetectorName) | .SourceMetadata.Data.Git as $g
  | select(.Verified or ($g.file | test("(^|/)(vendor|node_modules)/") | not))
  | "\(if .Verified then "LIVE" else "unchecked" end)  \(.DetectorName)  \($g.file):\($g.line)  commit \($g.commit[0:12])"' \
  "$out")" || die "could not read TruffleHog's results"
if [ -z "$found" ]; then
  echo "secret-scan: clean" >&2
  exit 0
fi
printf '%s\n' "$found" >&2
echo "secret-scan: FAILED. Rotate the secret, then rewrite the commit: removing it in a new one leaves it in history." >&2
exit 1
