# Shared pnpm checks. Copied by ci-toolkit: edit there, not here.
.PHONY: node-install node-format node-lint node-typecheck node-build node-test

node-install: ## Dependencies install from the lockfile unchanged
	pnpm install --frozen-lockfile

node-format: ## Prettier formatting
	pnpm format:check

node-lint: ## Lint
	pnpm lint

node-typecheck: ## TypeScript type check
	pnpm -r typecheck

node-build: ## Production build
	pnpm build

node-test: ## Unit tests
	pnpm test
