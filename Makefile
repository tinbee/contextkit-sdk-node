# This repo's checks. ci-toolkit creates this file once and never overwrites it.
include ci/node.mk
include ci/verify.mk

.PHONY: check

# `pnpm lint` is `tsc --noEmit`, the same as typecheck; both stay because CI ran both.
check: node-install node-format node-lint node-typecheck node-build node-test
