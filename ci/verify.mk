# Run before pushing. Copied by ci-toolkit: edit there, not here.
.PHONY: verify verify-local

# With gatehouse-run installed, the checks and the review run on a gatehouse machine (-w waits for the result
# and records the pass here, so the pre-push hook lets the commit through). This fails when it does, but make
# exits 2 on any failure: run gatehouse-run -w itself for its exit (1 a check failed, 2 blocking findings, 3
# anything else, which is never a pass). A repo outside the tinbee org needs -B,
# which sends the code: the machines can fetch only tinbee repos. Without gatehouse-run this is verify-local.
verify: ## All checks, then the review, on the committed HEAD (on a gatehouse machine when gatehouse-run is installed)
	@if command -v gatehouse-run >/dev/null 2>&1; then \
	  case "$$(git remote get-url origin 2>/dev/null)" in *github.com[:/]tinbee/*) b= ;; *) b=-B ;; esac; \
	  gatehouse-run -w $$b; rc=$$?; \
	  if [ $$rc -eq 3 ]; then echo "make verify: gatehouse could not run this (exit 3); make verify-local runs it on this machine" >&2; fi; \
	  exit $$rc; \
	else $(MAKE) --no-print-directory verify-local; fi

verify-local: ## All checks, then the review, on the committed HEAD, on this machine
	bash "$${CI_TOOLKIT:-$$HOME/workspace/tinbee/ci-toolkit}/local-ci/verify.sh"
