#!/usr/bin/env bash
# pi-shell test orchestrator — runs T1..T4, T4b adversarial and aggregates exit codes.
#
# Usage: bash test/run.sh
#
# Every suite is sandboxed (mktemp -d; HOME/ZDOTDIR/PI_SHELL_STATE_DIR never
# point at the real environment). The model smoke test in T4 is skipped
# cleanly when no credentials are ready (gate: pi auth check).
# T5 is a manual E2E checklist documented in README.md.

set -u
cd "$(dirname -- "$0")/.." || exit 1

total_fail=0
failed_suites=""

run_suite() {
	name=$1
	script=$2
	printf '\n=== %s (%s) ===\n' "$name" "$script"
	if bash "$script"; then
		printf '=== %s: PASS ===\n' "$name"
	else
		printf '=== %s: FAIL ===\n' "$name"
		total_fail=$((total_fail + 1))
		failed_suites="$failed_suites $name"
	fi
}

# Prerequisites (fail loudly rather than producing confusing suite failures).
for tool in zsh node sh; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		printf 'fatal: required tool not found: %s\n' "$tool" >&2
		exit 1
	fi
done
if ! command -v pi >/dev/null 2>&1; then
	printf 'fatal: pi not found on PATH (required for T4)\n' >&2
	exit 1
fi

run_suite "T1 installer" test/test-installer.sh
run_suite "T2 zsh integration" test/test-zsh.sh
run_suite "T3 @pi binary" test/test-pi-bin.sh
run_suite "T4 extension" test/test-extension.sh
run_suite "T4b adversarial" test/test-adversarial.sh

printf '\n========================================\n'
if [ "$total_fail" -eq 0 ]; then
	printf 'ALL SUITES PASSED (T5 = manual checklist in README.md)\n'
	exit 0
else
	printf 'FAILED SUITES:%s\n' "$failed_suites"
	exit 1
fi