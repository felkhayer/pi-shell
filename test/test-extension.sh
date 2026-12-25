#!/usr/bin/env bash
# T4 — the pi extension: clean load (--help shows the registered flag),
# state.ts probe against a fixture, and an optional model smoke test.
#
# Sandboxing: parts 1-2 run with sandboxed HOME/ZDOTDIR/PI_SHELL_STATE_DIR.
# The model smoke test (part 3) needs real credentials, so it restores the
# real HOME for that single invocation; it uses --no-session (in-memory,
# nothing persisted) and is gated on `pi auth check` — skipped cleanly when
# no credential is ready.
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
real_home=$HOME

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

PI_SHELL_PROBE_OUT="$SANDBOX/probe-out.txt" \
	PI_SHELL_STATE_DIR="$fixture" \
	PI_SHELL_SESSION_ID="probe-session" \
	PI_SHELL_INTEGRATION=1 \
	pi -e "$repo/test/fixtures/probe.ts" --help >"$SANDBOX/probe-stdout" 2>"$SANDBOX/probe-stderr"

if [ -f "$SANDBOX/probe-out.txt" ]; then
	passes=$(grep -c '^PASS' "$SANDBOX/probe-out.txt")
	if [ "$passes" -ge 12 ]; then
		ts_ok "state.ts probe: $passes checks PASS"
	else
		ts_bad "state.ts probe: only $passes PASS lines"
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

# --- part 3: model smoke (gated on credentials; SKIP is clean) ---
smoke_model=${PI_SHELL_SMOKE_MODEL:-}
if [ -z "$smoke_model" ] && [ -f "$real_home/.pi/agent/settings.json" ]; then
	smoke_model=$(sed -n 's/.*"defaultModel"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
		"$real_home/.pi/agent/settings.json" | head -1)
fi

if [ "${PI_SHELL_SKIP_MODEL_SMOKE:-0}" = "1" ]; then
	ts_skip "model smoke (PI_SHELL_SKIP_MODEL_SMOKE=1)"
elif [ -n "$smoke_model" ] && HOME="$real_home" pi auth check --model "$smoke_model" >/dev/null 2>&1; then
	if HOME="$real_home" PI_SHELL_STATE_DIR="$SANDBOX/state/pi-shell" \
		pi -e "$ext" -p --no-session "Réponds uniquement OK" \
		>"$SANDBOX/smoke-out" 2>"$SANDBOX/smoke-err"; then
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
	if HOME="$real_home" PI_SHELL_STATE_DIR="$inj_fixture" PI_SHELL_SESSION_ID="inj-sess" \
		PI_SHELL_INTEGRATION=1 \
		pi -e "$ext" --session-dir "$SANDBOX/sessions" --session-id "inj-run" \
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
	ts_skip "model smoke (no ready credentials: pi auth check --model ${smoke_model:-<none>})"
fi

ts_summary "T4 extension"