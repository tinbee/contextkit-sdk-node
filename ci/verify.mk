# Run before pushing. Copied by ci-toolkit: edit there, not here.
.PHONY: verify

verify: ## All checks, then the review, on the committed HEAD
	bash "$${CI_TOOLKIT:-$$HOME/workspace/tinbee/ci-toolkit}/local-ci/verify.sh"
