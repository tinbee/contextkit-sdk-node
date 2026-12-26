#!/usr/bin/env bash
# TruffleHog over the commits a change adds. Copied by ci-toolkit: edit there, not here.
#
#   secret-scan.sh [--strict] <base> <head>   commits in <head> that <base> does not have
#   secret-scan.sh [--strict] --all           the whole history of every branch
#   secret-scan.sh --strict --dir <path>      the files in a folder, such as one about to be published
#
# Exit: 0 clean, 1 a secret was found, 3 could not run.
# Fails on a secret that works, or one that could not be checked. To check one, TruffleHog
# sends it to its own provider. Under vendor/ and node_modules/ only a working one fails.
# --strict fails on every result, also one its provider refused, in any folder.
# --dir also reads hidden files. A file it cannot read, or a folder with nothing to read, is exit 3.
# It does not follow links, and misses a secret in git history (use --all) or in archives nested
# 5 deep or more.
# For a false positive, add `trufflehog:ignore` on that line.
set -euo pipefail

IMAGE=trufflesecurity/trufflehog@sha256:9c7a8325d43a4af2960d3f21d61a08981d8a1bf0542e007efa2e47097e386452 # 3.100.1

die() {
  echo "secret-scan: $*" >&2
  exit 3
}

usage="usage: secret-scan.sh [--strict] <base> <head> | [--strict] --all | --strict --dir <path>"
strict=false
all=false
dir=""
commits=()
while [ $# -gt 0 ]; do
  case "$1" in
    --strict) strict=true ;;
    --all) all=true ;;
    --dir)
      [ -n "${2:-}" ] && [ -z "$dir" ] || die "$usage"
      dir="$2"
      shift
      ;;
    -* | "") die "$usage" ;;
    *) commits+=("$1") ;;
  esac
  shift
done

if [ -n "$dir" ]; then
  [ "$strict" = true ] && [ "$all" = false ] && [ ${#commits[@]} -eq 0 ] || die "$usage"
  [ -d "$dir" ] || die "not a folder: $dir"
  mount="$(CDPATH='' cd -- "$dir" && pwd -P):/scan:ro" || die "cannot open $dir"
  source=(filesystem /scan)
else
  source=(git file:///repo)
  if [ "$all" = true ]; then
    [ ${#commits[@]} -eq 0 ] || die "$usage"
  else
    [ ${#commits[@]} -eq 2 ] || die "$usage"
    head="$(git rev-parse --verify "${commits[1]}^{commit}")" || die "not a commit: ${commits[1]}"
    base="$(git merge-base "${commits[0]}" "$head")" || die "no merge base between ${commits[0]} and ${commits[1]}"
    [ "$base" != "$head" ] || exit 0
    source+=("--since-commit=$base" "--branch=$head")
  fi
  mount="$(cd "$(git rev-parse --git-common-dir)" && pwd):/repo/.git:ro"
fi
results=verified,unknown
[ "$strict" = false ] || results=verified,unknown,unverified

out="$(mktemp)"
trap 'rm -f "$out" "$out.log"' EXIT
rc=0
docker run --rm -v "$mount" "$IMAGE" "${source[@]}" \
  --results="$results" --fail --fail-on-scan-errors --no-update --json \
  >"$out" 2>"$out.log" || rc=$?

[ "$rc" = 0 ] || [ "$rc" = 183 ] || {
  tail -5 "$out.log" >&2
  die "TruffleHog did not finish (exit $rc)"
}

# Where it is, never what it is: this output ends up in logs. Bundled third-party code is
# full of example URLs, so there only a secret that works counts, unless --strict.
found="$(jq -r --argjson strict "$strict" 'select(.DetectorName)
  | (.SourceMetadata.Data | .Git // .Filesystem) as $at
  | ($at.file // "commit message" | ltrimstr("/scan/")) as $file
  | select($strict or .Verified or ($file | test("(^|/)(vendor|node_modules)/") | not))
  | (if .Verified then "LIVE" elif .VerificationError then "unchecked" else "unconfirmed" end) as $state
  | "\($state)  \(.DetectorName)  \($file):\($at.line)\(if $at.commit then "  commit \($at.commit[0:12])" else "" end)"' \
  "$out")" || die "could not read TruffleHog's results"
if [ -n "$found" ]; then
  printf '%s\n' "$found" >&2
  if [ -n "$dir" ]; then
    echo "secret-scan: FAILED. Take the secret out of the folder, and rotate it if it was ever real." >&2
  else
    echo "secret-scan: FAILED. Rotate the secret, then rewrite the commit: removing it in a new one leaves it in history." >&2
  fi
  exit 1
fi

# In a folder scan, TruffleHog logs a file it could not read and still exits 0. A folder Docker
# cannot see is mounted empty, which also looks clean. The log also holds Docker's own lines,
# such as an image download, which are not JSON.
if [ -n "$dir" ]; then
  unread="$(jq -Rr 'fromjson? | objects | select(.level == "error")
    | "\(.path // "" | ltrimstr("/scan/"))  \(.error // .msg)"' "$out.log")" || die "could not read TruffleHog's log"
  [ -z "$unread" ] || {
    printf '%s\n' "$unread" >&2
    die "some files could not be scanned"
  }
  chunks="$(jq -Rr 'fromjson? | objects | select(.msg == "finished scanning") | .chunks' "$out.log")" \
    || die "could not read TruffleHog's log"
  [ "${chunks:-0}" -gt 0 ] || die "nothing to scan in $dir"
fi
echo "secret-scan: clean" >&2
