# The runners manage their own builds. Never run them concurrently on one schema.
.NOTPARALLEL:
.PHONY: help build test test-full test-performance test-contracts lint lint-shell lint-sql

help: ## Show these commands
	@awk -F ': ## ' '/^[a-z-]+: ## / {printf "  make %-18s %s\n", $$1, $$2}' Makefile

build: ## Build the release ZIP in an empty schema (LOGGER_CONNECT)
	@: "$${LOGGER_CONNECT:?Export LOGGER_CONNECT before running make $@}"
	@env -u LOGGER_ADMIN_CONNECT ./build/build.sh

test: ## Run functional tests in an empty schema (LOGGER_CONNECT)
	@: "$${LOGGER_CONNECT:?Export LOGGER_CONNECT before running make $@}"
	@env -u LOGGER_ADMIN_CONNECT ./tests/run-tests.sh

test-full: ## Run upgrade and fresh install scenarios (LOGGER_ADMIN_CONNECT)
	@: "$${LOGGER_ADMIN_CONNECT:?Export LOGGER_ADMIN_CONNECT before running make $@}"
	@env -u LOGGER_CONNECT ./tests/run-tests.sh --full-matrix

test-performance: ## Run performance tests in an empty schema (LOGGER_CONNECT)
	@: "$${LOGGER_CONNECT:?Export LOGGER_CONNECT before running make $@}"
	@env -u LOGGER_ADMIN_CONNECT ./tests/run-performance-tests.sh

test-contracts: ## Run shell contracts without Oracle
	@set -e; for test in tests/*-contract-test.sh; do \
		echo "Running $$test"; \
		bash "$$test"; \
	done

lint: ## Run both lint checks
lint: lint-shell lint-sql

lint-shell: ## Check Bash scripts with ShellCheck
	@shellcheck -s bash -S warning -x -P tests:build:tests/lib build/*.sh tests/*.sh tests/lib/*.sh

lint-sql: ## Check PL/SQL with ZPA (Java 21)
	@./tests/lint-sql.sh
