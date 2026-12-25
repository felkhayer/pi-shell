#!/usr/bin/env bash
# T4 — the pi extension: clean load (--help shows the registered flag),
# state.ts probe against a fixture, and an optional model smoke test.
#
# Sandboxing: every pi invocation uses sandboxed HOME/ZDOTDIR/state dirs.
# For the optional model smoke test, only the required config/auth files are
# copied from the real agent dir into a temporary agent dir; the real HOME is
# never restored and pi never writes to it.
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
real_home=$HOME
real_agent_dir=${PI_CODING_AGENT_DIR:-$real_home/.pi/agent}

ts_sandbox t4
trap ts_cleanup EXIT

ext="$repo/extensions/pi-shell"

# --- part 1: extension loads cleanly, flag registered ---
if pi -e "$ext" --help >"$SANDBOX/help-out" 2>"$SANDBOX/help-err"; then
	ts_ok "pi -e extensions/pi-shell --help exits 0 (clean load)"
else
	ts_bad "pi -e extensions/pi-shell --help (exit $?)"
	sed 's/^/    err: /' "$SANDBOX/help-err" >&2 || true
fi
if grep -q -- '--pi-shell-context' "$SANDBOX/help-out"; then
	ts_ok "--pi-shell-context visible in pi --help (flag registered)"
else
	ts_bad "--pi-shell-context missing from --help"
fi

# --- part 2: state.ts probe against a fixture ---
fixture="$SANDBOX/probe-state"
mkdir -p "$fixture/history" "$fixture/sessions"
cat >"$fixture/history/probe-session.jsonl" <<'JSONL'
{"ts":"2025-01-01T00:00:00Z","cwd":"/fixture/cwd","exit":0,"cmd":"first"}
{"ts":"2025-01-01T00:00:01Z","cwd":"/fixture/other","exit":1,"cmd":"second"}
this line is not json {{{
{"ts":"2025-01-01T00:00:02Z","cwd":"/fixture/cwd","exit":0,"cmd":"third"}
JSONL
# readHistory("../../outside") resolves here if it fails to validate sid.
cat >"$SANDBOX/outside.jsonl" <<'JSONL'
{"ts":"2025-01-01T00:00:00Z","cwd":"/fixture/cwd","exit":0,"cmd":"outside-canary"}
JSONL

probe_rc=0
PI_SHELL_PROBE_OUT="$SANDBOX/probe-out.txt" \
	PI_SHELL_STATE_DIR="$fixture" \
	PI_SHELL_SESSION_ID="probe-session" \
	PI_SHELL_INTEGRATION=1 \
	pi -e "$repo/test/fixtures/probe.ts" --help >"$SANDBOX/probe-stdout" 2>"$SANDBOX/probe-stderr" || probe_rc=$?

if [ "$probe_rc" -ne 0 ]; then
	ts_bad "state.ts probe: pi exited $probe_rc"
fi
if [ -f "$SANDBOX/probe-out.txt" ]; then
	passes=$(grep -c '^PASS' "$SANDBOX/probe-out.txt")
	if [ "$passes" -eq 17 ]; then
		ts_ok "state.ts probe: $passes checks PASS"
	else
		ts_bad "state.ts probe: expected 17 PASS lines, got $passes"
	fi
	if grep -q '^FAIL' "$SANDBOX/probe-out.txt"; then
		ts_bad "state.ts probe: FAIL lines present"
		grep '^FAIL' "$SANDBOX/probe-out.txt" >&2 || true
	else
		ts_ok "state.ts probe: no FAIL"
	fi
else
	ts_bad "state.ts probe: no output file (extension load failed?)"
	sed 's/^/    stderr: /' "$SANDBOX/probe-stderr" | head -20 >&2 || true
fi

# --- part 2b: extension API behavior through a mock ExtensionAPI ---
api_fixture="$SANDBOX/api-probe-state"
mkdir -p "$api_fixture/history"
cat >"$api_fixture/history/api-probe-session.jsonl" <<JSONL
{"ts":"2025-01-01T00:00:00Z","cwd":"$PWD","exit":0,"cmd":"echo api-probe-canary"}
JSONL
api_probe_rc=0
env -u PI_SHELL_INTEGRATION -u PI_SHELL_SESSION_ID \
	PI_SHELL_PROBE_OUT="$SANDBOX/api-probe-out.txt" PI_SHELL_STATE_DIR="$api_fixture" \
	pi -e "$repo/test/fixtures/extension-api-probe.ts" --help \
	>"$SANDBOX/api-probe-stdout" 2>"$SANDBOX/api-probe-stderr" || api_probe_rc=$?
if [ "$api_probe_rc" -eq 0 ]; then
	ts_ok "extension API probe exits 0"
else
	ts_bad "extension API probe: pi exited $api_probe_rc"
fi
if [ -f "$SANDBOX/api-probe-out.txt" ]; then
	api_passes=$(grep -c '^PASS' "$SANDBOX/api-probe-out.txt")
	if [ "$api_passes" -eq 10 ]; then
		ts_ok "extension API probe: 10 checks PASS"
	else
		ts_bad "extension API probe: expected 10 PASS lines, got $api_passes"
	fi
	if grep -q '^FAIL' "$SANDBOX/api-probe-out.txt"; then
		ts_bad "extension API probe: FAIL lines present"
		grep '^FAIL' "$SANDBOX/api-probe-out.txt" >&2 || true
	else
		ts_ok "extension API probe: no FAIL"
	fi
else
	ts_bad "extension API probe: no output file"
	sed 's/^/    stderr: /' "$SANDBOX/api-probe-stderr" | head -20 >&2 || true
fi

# --- part 3: model smoke (gated on credentials; SKIP is clean) ---
# run_pi_sandbox is the only way part 3 invokes pi. In particular, do not
# replace HOME with real_home here: copied credentials live in smoke_agent.
run_pi_sandbox() {
	env -u PI_MODEL -u PI_PROVIDER -u PI_SESSION_ID \
		HOME="$SANDBOX/home" \
		PI_CODING_AGENT_DIR="$smoke_agent" \
		PI_MANAGED_INSTALL_ROOT="$SANDBOX/managed-install" \
		PI_CODING_AGENT_SESSION_DIR="$SANDBOX/sessions" \
		XDG_CONFIG_HOME="$SANDBOX/config" XDG_CACHE_HOME="$SANDBOX/cache" \
		XDG_DATA_HOME="$SANDBOX/data" \
		PI_SHELL_STATE_DIR="${PI_SHELL_STATE_DIR:-$SANDBOX/state/pi-shell}" \
		PI_SHELL_SESSION_ID="${PI_SHELL_SESSION_ID:-}" \
		PI_SHELL_INTEGRATION="${PI_SHELL_INTEGRATION:-}" \
		pi "$@"
}

smoke_model=${PI_SHELL_SMOKE_MODEL:-}
if [ -z "$smoke_model" ] && [ -f "$real_agent_dir/settings.json" ]; then
	smoke_model=$(sed -n 's/.*"defaultModel"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
		"$real_agent_dir/settings.json" | head -1)
fi

if [ "${PI_SHELL_SKIP_MODEL_SMOKE:-0}" = "1" ]; then
	ts_skip "model smoke (PI_SHELL_SKIP_MODEL_SMOKE=1)"
elif [ -z "$smoke_model" ]; then
	ts_skip "model smoke (no defaultModel configured)"
else
	# Copy only the files needed to resolve the configured model. The
	# sandbox is mode 0700 from mktemp and is removed by ts_cleanup.
	smoke_agent="$SANDBOX/smoke-agent"
	mkdir -p "$smoke_agent"
	for f in auth.json settings.json models.json models-store.json; do
		if [ -f "$real_agent_dir/$f" ]; then
			cp -p "$real_agent_dir/$f" "$smoke_agent/$f"
		fi
	done
	if run_pi_sandbox auth check --model "$smoke_model" --no-refresh \
		>"$SANDBOX/auth-check-out" 2>"$SANDBOX/auth-check-err"; then
		if run_pi_sandbox -e "$ext" --no-extensions --no-mcp --no-skills \
			--no-prompt-templates --no-context-files \
			-p --no-session --session-dir "$SANDBOX/sessions" \
			"Réponds uniquement OK" >"$SANDBOX/smoke-out" 2>"$SANDBOX/smoke-err"; then
			if grep -qi 'OK' "$SANDBOX/smoke-out"; then
				ts_ok "model smoke: pi answered (extension ran end-to-end)"
			else
				ts_bad "model smoke: unexpected reply: $(head -c 200 "$SANDBOX/smoke-out")"
			fi
		else
			rc=$?
			ts_bad "model smoke: pi exited $rc ($(head -c 200 "$SANDBOX/smoke-err"))"
		fi

		# Deterministic injection test: with --pi-shell-context + an integrated
		# fixture, the pi-shell/context message must land in the session file.
		# Sessions are sandboxed via --session-dir; the tiny model turn is
		# incidental (the assertion reads the file, not the reply).
		# NB: the flag must precede `-p --` (pi 1.11.0's parser lets an unknown
		# flag swallow the next non-flag argument) — this is the order @pi emits.
		inj_fixture="$SANDBOX/inj-state"
		mkdir -p "$inj_fixture/history"
		cat >"$inj_fixture/history/inj-sess.jsonl" <<JSONL
{"ts":"2025-01-01T00:00:00Z","cwd":"$PWD","exit":0,"cmd":"echo pi-shell-injection-canary-42"}
JSONL
		if PI_SHELL_STATE_DIR="$inj_fixture" PI_SHELL_SESSION_ID="inj-sess" \
			PI_SHELL_INTEGRATION=1 \
			run_pi_sandbox -e "$ext" --no-extensions --no-mcp --no-skills \
			--no-prompt-templates --no-context-files \
			--session-dir "$SANDBOX/sessions" --session-id "inj-run" \
			-p --pi-shell-context -- "OK" >"$SANDBOX/inj-out" 2>"$SANDBOX/inj-err"; then
			if grep -rq 'pi-shell-injection-canary-42' "$SANDBOX/sessions" 2>/dev/null; then
				ts_ok "injection: --pi-shell-context context message persisted in session"
			else
				ts_bad "injection: canary missing from session file"
			fi
		else
			ts_bad "injection: pi run failed ($(head -c 200 "$SANDBOX/inj-err"))"
		fi
	else
		ts_skip "model smoke (copied credentials not ready: pi auth check --model $smoke_model)"
	fi
fi

ts_summary "T4 extension"