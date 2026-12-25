# Shared helpers for pi-shell test suites. Source this, do not execute it.
# Counters: PI_TS_PASS / PI_TS_FAIL / PI_TS_SKIP. A suite exits 0 when
# PI_TS_FAIL == 0 (skips are acceptable), 1 otherwise.

PI_TS_PASS=0
PI_TS_FAIL=0
PI_TS_SKIP=0

ts_ok() {
	PI_TS_PASS=$((PI_TS_PASS + 1))
	printf '  ok   %s\n' "$1"
}

ts_bad() {
	PI_TS_FAIL=$((PI_TS_FAIL + 1))
	printf '  FAIL %s\n' "$1" >&2
}

ts_skip() {
	PI_TS_SKIP=$((PI_TS_SKIP + 1))
	printf '  skip %s\n' "$1"
}

# ts_run <desc> <cmd...> — ok when the command exits 0 (output suppressed).
ts_run() {
	local desc=$1
	shift
	if "$@" >/dev/null 2>&1; then
		ts_ok "$desc"
	else
		ts_bad "$desc (command failed: $*)"
	fi
}

# ts_expect <desc> <expected> <actual>
ts_expect() {
	if [ "$2" = "$3" ]; then
		ts_ok "$1"
	else
		ts_bad "$1 (expected [$2], got [$3])"
	fi
}

# ts_contains <desc> <haystack-file> <needle>
ts_contains() {
	if grep -qF -- "$3" "$2" 2>/dev/null; then
		ts_ok "$1"
	else
		ts_bad "$1 (missing [$3] in $2)"
	fi
}

ts_summary() {
	local suite=$1
	printf '%s summary: %d ok, %d fail, %d skip\n' "$suite" "$PI_TS_PASS" "$PI_TS_FAIL" "$PI_TS_SKIP"
	[ "$PI_TS_FAIL" -eq 0 ]
}

# Create an isolated sandbox; exports HOME/ZDOTDIR/XDG_STATE_DIR/PI_SHELL_STATE_DIR.
# Usage: ts_sandbox <name>  (sets $SANDBOX)
ts_sandbox() {
	SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/pi-shell-test-$1.XXXXXX") || {
		printf 'fatal: mktemp failed\n' >&2
		exit 1
	}
	# Isolate every pi/zsh state location, including managed-install and
	# ambient PI-session overrides. Nothing in a suite may need the real HOME.
	unset PI_SESSION_ID PI_MODEL PI_PROVIDER PI_REASONING_LEVEL
	unset PI_SHELL_LOADED PI_SHELL__BIN PI_SHELL_SESSION_ID PI_SHELL_SESSION_NAME
	unset PI_SHELL_HISTORY_ENABLED PI_SHELL_HISTORY_MAX_ENTRIES PI_SHELL_REDACT_REGEX
	unset PI_SHELL_CONTEXT PI_SHELL_PI_BIN PI_SHELL_SHELL_PID PI_SHELL_HOME PI_SHELL_INTEGRATION
	export HOME="$SANDBOX/home"
	export ZDOTDIR="$SANDBOX/zdot"
	export XDG_STATE_HOME="$SANDBOX/state"
	export XDG_CONFIG_HOME="$SANDBOX/config"
	export XDG_CACHE_HOME="$SANDBOX/cache"
	export XDG_DATA_HOME="$SANDBOX/data"
	export PI_CODING_AGENT_DIR="$SANDBOX/agent"
	export PI_CODING_AGENT_SESSION_DIR="$SANDBOX/sessions"
	export PI_MANAGED_INSTALL_ROOT="$SANDBOX/managed-install"
	export PI_SHELL_STATE_DIR="$SANDBOX/state/pi-shell"
	mkdir -p "$HOME" "$ZDOTDIR" "$XDG_STATE_HOME" "$XDG_CONFIG_HOME" \
		"$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$PI_CODING_AGENT_DIR" \
		"$PI_CODING_AGENT_SESSION_DIR" "$PI_MANAGED_INSTALL_ROOT"
}

ts_cleanup() {
	[ -n "${SANDBOX:-}" ] && rm -rf -- "$SANDBOX"
	SANDBOX=""
}