#!/usr/bin/env bash
# T3 — the @pi binary: argv contract, env contract, stdin neutralization,
# flag handling, exit-code propagation. Uses a stub pi via PI_SHELL_PI_BIN
# that journals argv + env + stdin state.
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
ts_sandbox t3
trap ts_cleanup EXIT

atpi="$repo/bin/@pi"
stub_log="$SANDBOX/argv.log"

mkdir -p "$SANDBOX/bin"
cat >"$SANDBOX/bin/pi" <<'STUB'
#!/bin/sh
log=${PI_SHELL_STUB_LOG:?}
: >"$log"
for a in "$@"; do printf 'ARG\t%s\n' "$a" >>"$log"; done
env | grep '^PI_SHELL_' | sort >>"$log"
if read -r _l; then printf 'STDIN\t%s\n' "$_l" >>"$log"; else printf 'STDIN\t<eof>\n' >>"$log"; fi
exit "${PI_SHELL_STUB_EXIT:-0}"
STUB
chmod +x "$SANDBOX/bin/pi"

export PI_SHELL_STUB_LOG="$stub_log"
export PI_SHELL_PI_BIN="$SANDBOX/bin/pi"

sid_regex='^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'

# --- basic invocation: @pi "hello world" ---
echo "piped-stdin-must-not-reach-pi" | "$atpi" "hello world" 2>"$SANDBOX/err-basic"
rc=$?
ts_expect "basic invocation exits 0" "0" "$rc"
ts_contains "argv: --session-id" "$stub_log" "ARG	--session-id"
ts_contains "argv: -p" "$stub_log" "ARG	-p"
ts_contains "argv: -- separator" "$stub_log" "ARG	--"
last=$(grep '^ARG' "$stub_log" | tail -1)
ts_expect "argv: prompt is last arg (joined)" "ARG	hello world" "$last"
second_last=$(grep '^ARG' "$stub_log" | tail -2 | head -1)
ts_expect "argv: -- precedes prompt" "ARG	--" "$second_last"
sid_line=$(grep -A1 '^ARG	--session-id$' "$stub_log" | sed -n 2p)
sid_val=${sid_line#ARG$'\t'}
if printf '%s' "$sid_val" | grep -qE "$sid_regex"; then
	ts_ok "session id passed to pi is valid: $sid_val"
else
	ts_bad "session id invalid: [$sid_val]"
fi
ts_contains "env: PI_SHELL_INTEGRATION=1" "$stub_log" "PI_SHELL_INTEGRATION=1"
ts_contains "env: PI_SHELL_SESSION_ID matches argv" "$stub_log" "PI_SHELL_SESSION_ID=$sid_val"
ts_contains "env: PI_SHELL_STATE_DIR set" "$stub_log" "PI_SHELL_STATE_DIR=$PI_SHELL_STATE_DIR"
ts_contains "env: PI_SHELL_CWD set" "$stub_log" "PI_SHELL_CWD=$PWD"
ts_contains "env: PI_SHELL_SESSION_NAME exported (empty ok)" "$stub_log" "PI_SHELL_SESSION_NAME="
if grep -q '^PI_SHELL_TTY=' "$stub_log"; then
	ts_ok "env: PI_SHELL_TTY exported"
else
	ts_bad "env: PI_SHELL_TTY missing"
fi
ts_expect "stdin neutralized (</dev/null)" "STDIN	<eof>" "$(grep '^STDIN' "$stub_log")"

# --- -n demo q => --name pi-demo ---
"$atpi" -n demo q 2>/dev/null
ts_contains "-n: --name flag" "$stub_log" "ARG	--name"
ts_contains "-n: name sanitized to pi-demo" "$stub_log" "ARG	pi-demo"
ts_expect "-n: prompt last" "ARG	q" "$(grep '^ARG' "$stub_log" | tail -1)"

"$atpi" --name "my session!" q2 2>/dev/null
ts_contains "--name long form sanitized" "$stub_log" "ARG	pi-my-session
"

# --- --fresh q => --no-session, no --session-id ---
"$atpi" --fresh q 2>/dev/null
ts_contains "--fresh: --no-session" "$stub_log" "ARG	--no-session"
if grep -q '^ARG	--session-id$' "$stub_log"; then
	ts_bad "--fresh: --session-id should be dropped"
else
	ts_ok "--fresh: --session-id dropped"
fi

# --- -- -foo: prompt starting with dash ---
"$atpi" -- -foo 2>/dev/null
ts_expect "-- : -- precedes prompt" "ARG	--" "$(grep '^ARG' "$stub_log" | tail -2 | head -1)"
ts_expect "-- : -foo passed as prompt" "ARG	-foo" "$(grep '^ARG' "$stub_log" | tail -1)"

# --- @file in prompt passed verbatim ---
"$atpi" "see @README.md and -x" 2>/dev/null
ts_expect "@path prompt verbatim" "ARG	see @README.md and -x" "$(grep '^ARG' "$stub_log" | tail -1)"

# --- multi-word prompt joined ---
"$atpi" hello big world 2>/dev/null
ts_expect "multi-word prompt joined" "ARG	hello big world" "$(grep '^ARG' "$stub_log" | tail -1)"

# --- PI_SHELL_CONTEXT=1 => --pi-shell-context ---
PI_SHELL_CONTEXT=1 "$atpi" q 2>/dev/null
ts_contains "PI_SHELL_CONTEXT=1 adds --pi-shell-context" "$stub_log" "ARG	--pi-shell-context"
"$atpi" q 2>/dev/null
if grep -q '^ARG	--pi-shell-context$' "$stub_log"; then
	ts_bad "--pi-shell-context leaked without PI_SHELL_CONTEXT"
else
	ts_ok "--pi-shell-context absent by default"
fi

# --- --session-id: prints id, exit 0 ---
out=$("$atpi" --session-id 2>/dev/null)
rc=$?
ts_expect "--session-id exits 0" "0" "$rc"
if printf '%s' "$out" | grep -qE "$sid_regex"; then
	ts_ok "--session-id prints a valid id: $out"
else
	ts_bad "--session-id output invalid: [$out]"
fi

# --- exit code propagation ---
PI_SHELL_STUB_EXIT=42 "$atpi" q 2>/dev/null
ts_expect "exit code propagated (42)" "42" "$?"

# --- missing pi binary ---
PI_SHELL_PI_BIN=/nonexistent/pi-xyz "$atpi" q 2>"$SANDBOX/err-nopi"
ts_expect "missing pi binary exits 127" "127" "$?"
ts_contains "missing pi binary: clear error" "$SANDBOX/err-nopi" "not executable"

# --- -n without value ---
"$atpi" -n 2>"$SANDBOX/err-noname"
ts_expect "-n without value exits 2" "2" "$?"

# --- no prompt => usage, exit 2 ---
"$atpi" 2>"$SANDBOX/err-noprompt"
ts_expect "no prompt exits 2" "2" "$?"
ts_contains "no prompt: usage on stderr" "$SANDBOX/err-noprompt" "Usage"

# --- -h => usage, exit 0 ---
out=$("$atpi" -h 2>/dev/null)
ts_expect "-h exits 0" "0" "$?"
printf '%s' "$out" | grep -q -- '--session-id' && ts_ok "-h documents --session-id" || ts_bad "-h missing --session-id"

# --- state dir created under umask 077 ---
"$atpi" q 2>/dev/null
if [[ -d $PI_SHELL_STATE_DIR ]]; then
	perm=$(stat -f '%Lp' "$PI_SHELL_STATE_DIR" 2>/dev/null || stat -c '%a' "$PI_SHELL_STATE_DIR")
	ts_expect "state dir created 0700" "700" "$perm"
else
	ts_bad "state dir not created"
fi

# --- -m local:off => --model local:off (value adjacent, prompt still last) ---
"$atpi" -m local:off q 2>/dev/null
ts_contains "-m: --model flag" "$stub_log" "ARG	--model"
ts_expect "-m: value adjacent" "ARG	local:off" "$(grep -A1 '^ARG	--model$' "$stub_log" | sed -n 2p)"
ts_expect "-m: prompt last" "ARG	q" "$(grep '^ARG' "$stub_log" | tail -1)"

# --- PI_SHELL_MODEL env applies ---
PI_SHELL_MODEL=splash/local:high "$atpi" q 2>/dev/null
ts_contains "PI_SHELL_MODEL applied" "$stub_log" "ARG	splash/local:high"

# --- -m wins over PI_SHELL_MODEL ---
PI_SHELL_MODEL=envmodel:off "$atpi" -m flagmodel:high q 2>/dev/null
ts_contains "-m wins over env" "$stub_log" "ARG	flagmodel:high"
if grep -q '^ARG	envmodel:off$' "$stub_log"; then
	ts_bad "env model leaked despite -m"
else
	ts_ok "env model not used when -m given"
fi

# --- no model => no --model ---
"$atpi" q 2>/dev/null
if grep -q '^ARG	--model$' "$stub_log"; then
	ts_bad "--model leaked without -m/PI_SHELL_MODEL"
else
	ts_ok "--model absent by default"
fi

# --- invalid -m values => exit 2, pi never called ---
"$atpi" -m 2>"$SANDBOX/err-model-noval"
ts_expect "-m without value exits 2" "2" "$?"
"$atpi" -m --session-id q 2>"$SANDBOX/err-model-dash"
ts_expect "-m dash value exits 2" "2" "$?"
"$atpi" -m "bad model" q 2>"$SANDBOX/err-model-space"
ts_expect "-m value with space exits 2" "2" "$?"

# --- invalid PI_SHELL_MODEL => warn + ignore, invocation proceeds ---
PI_SHELL_MODEL="-bad" "$atpi" q 2>"$SANDBOX/err-envmodel"
ts_expect "invalid PI_SHELL_MODEL ignored (exit 0)" "0" "$?"
ts_contains "invalid PI_SHELL_MODEL warns" "$SANDBOX/err-envmodel" "PI_SHELL_MODEL"
if grep -q '^ARG	--model$' "$stub_log"; then
	ts_bad "invalid env model passed to pi"
else
	ts_ok "invalid env model not passed to pi"
fi

# --- -h documents the model option ---
out=$("$atpi" -h 2>/dev/null)
if printf '%s' "$out" | grep -q -- '--model'; then
	ts_ok "-h documents --model"
else
	ts_bad "-h missing --model"
fi

ts_summary "T3 @pi binary"