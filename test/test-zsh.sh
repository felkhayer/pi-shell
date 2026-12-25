#!/usr/bin/env bash
# T2 — zsh integration: functions, redaction, JSON escaping, record/purge,
# session-id stability, dispatcher. All run through `zsh -f` (non-interactive:
# no precmd/preexec/zle fire — functions are tested directly, per plan).
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
ts_sandbox t2
trap ts_cleanup EXIT

export PI_SHELL_TEST_SCRIPT="$repo/shells/zsh/pi-shell.zsh"
export PI_SHELL_TEST_SANDBOX="$SANDBOX"

# zcheck <name> — reads a zsh script on stdin, runs it with zsh -f, ok on exit 0.
zcheck() {
	local name=$1
	local f="$SANDBOX/z-$name.zsh"
	cat >"$f"
	if zsh -f "$f" >"$SANDBOX/out-$name" 2>"$SANDBOX/err-$name"; then
		ts_ok "$name"
	else
		ts_bad "$name"
		sed 's/^/    out: /' "$SANDBOX/out-$name" >&2 || true
		sed 's/^/    err: /' "$SANDBOX/err-$name" >&2 || true
	fi
}

# ---------------------------------------------------------------- source ----
zcheck source-noninteractive <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
for f in _pi-shell-json-escape _pi-shell-json-unescape _pi-shell-redact _pi-shell-record \
	 _pi-shell-state-dir _pi-shell-session-id _pi-shell-bin _pi-shell-context \
	 _pi-shell-status _pi-shell-forget pi-shell; do
	(( $+functions[$f] )) || fail "function not defined: $f"
done
(( ${precmd_functions[(I)_pi-shell-precmd]:-0} == 0 )) || fail "precmd hook registered in non-interactive"
(( ${preexec_functions[(I)_pi-shell-preexec]:-0} == 0 )) || fail "preexec hook registered in non-interactive"
ZSH

zcheck double-source-noop <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
unfunction _pi-shell-json-escape
source "$PI_SHELL_TEST_SCRIPT"
(( $+functions[_pi-shell-json-escape] )) && fail "double-source re-defined functions"
(( $+functions[pi-shell] )) || fail "double-source broke dispatcher"
ZSH

# ----------------------------------------------------------- json-escape ----
zcheck json-escape <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
raw=$'he said "hi" back\\slash\nsecond\ttab\007\033ctrl\001\036'
esc=$(_pi-shell-json-escape "$raw")
expected='he said \"hi\" back\\slash\nsecond\ttabctrl'
[[ $esc == "$expected" ]] || fail "escape mismatch: [$esc]"
# other control chars stripped
[[ $esc != *$'\007'* && $esc != *$'\033'* && $esc != *$'\001'* ]] || fail "control chars not stripped"
# valid JSON when wrapped in quotes (via node)
printf '%s' "$esc" | node -e '
let s = "";
process.stdin.on("data", (d) => (s += d)).on("end", () => {
  try { JSON.parse("\"" + s + "\""); } catch (e) { console.error("invalid JSON: " + e.message); process.exit(1); }
});' || fail "escaped output is not valid JSON"
# empty string escapes to empty
[[ -z $(_pi-shell-json-escape "") ]] || fail "empty escape not empty"
ZSH

# --------------------------------------------------------------- redact -----
zcheck redact <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"

check_masked() {
	local input=$1 secret=$2 desc=$3
	local out
	out=$(printf '%s' "$input" | _pi-shell-redact) || fail "redact failed: $desc"
	[[ $out == *[redacted]* ]] || fail "not redacted ($desc): $out"
	[[ $out != *"$secret"* ]] || fail "secret survived ($desc): $out"
}

check_masked 'export KEY=sk-abc123456789ABCDEFGHIJ' 'abc123456789' 'sk- token'
check_masked 'ghp_abc123456789ABCDEF' 'abc123456789' 'ghp_ token'
check_masked 'github_pat_11ABC123456789xyz' '11ABC123456789xyz' 'github_pat_ token'
check_masked 'glpat-abc123XYZ456789' 'abc123XYZ456789' 'glpat- token'
check_masked 'aws: AKIAIOSFODNN7EXAMPLE' 'IOSFODNN7EXAMPLE' 'AKIA key'
check_masked 'aws: ASIAQEZCB6VM7EXAMPLE' 'QEZCB6VM7EXAMPLE' 'ASIA key'
check_masked 'xoxb-1234567890-abcdef123456' '1234567890' 'xoxb token'
check_masked 'xoxp-abc123456789' 'abc123456789' 'xoxp token'
check_masked 'hf_abc123456789XYZ' 'abc123456789XYZ' 'hf_ token'
check_masked 'npm_abc123456789XYZ' 'abc123456789XYZ' 'npm_ token'
check_masked 'AIzaSyA1234567890BCDEFGHI' 'SyA1234567890' 'AIza key'
check_masked '-----BEGIN OPENSSH PRIVATE KEY-----' 'BEGIN OPENSSH PRIVATE KEY' 'PEM BEGIN marker'
check_masked '-----END RSA PRIVATE KEY-----' 'END RSA PRIVATE KEY' 'PEM END marker'
check_masked 'curl https://user:hunter2@private.example.com/x' 'hunter2' 'URL creds'
check_masked 'curl -H "Authorization: Bearer ghpSecretToken123456"' 'ghpSecretToken123456' 'Bearer token'
check_masked 'export password=hunter2' 'hunter2' 'password='
check_masked 'token=abc123def456' 'abc123def456' 'token='
check_masked 'api_key=xyz789secret' 'xyz789secret' 'api_key='
check_masked 'apikey=xyz789secret' 'xyz789secret' 'apikey='
check_masked 'api-key=xyz789secret' 'xyz789secret' 'api-key='
check_masked 'my_secret=hunter2' 'hunter2' 'my_secret='
check_masked 'mysql -pSuperSecret123 -e "select 1"' 'SuperSecret123' 'mysql -p attached'
check_masked 'sshpass -p hunter2 ssh user@host' 'hunter2' 'sshpass -p separated'

# no gross false positives
for safe in 'ls -la' 'echo hello' 'git status' 'ps -p 1234' 'git push -p origin'; do
	out=$(printf '%s' "$safe" | _pi-shell-redact) || fail "redact failed on safe input"
	[[ $out == "$safe" ]] || fail "false positive on [$safe]: $out"
done

# user-supplied extra rule (export inside the subshell so BOTH sides see it)
out=$(export PI_SHELL_REDACT_REGEX='CONFIDENTIAL-[A-Za-z0-9]+'; printf '%s' 'cat CONFIDENTIAL-abc123' | _pi-shell-redact)
[[ $out == *[redacted]* && $out != *abc123* ]] || fail "PI_SHELL_REDACT_REGEX not applied: $out"

# invalid user rule: warning, built-ins still work, no crash
export PI_SHELL_REDACT_REGEX='[unclosed'
out=$(printf '%s' 'sk-abc123456789XYZ' | _pi-shell-redact 2>"$PI_SHELL_TEST_SANDBOX/redact-err") || fail "redact crashed on invalid user regex"
[[ $out == *[redacted]* ]] || fail "built-ins dropped when user regex invalid: $out"
grep -qi 'warning' "$PI_SHELL_TEST_SANDBOX/redact-err" || fail "invalid user regex produced no warning"
unset PI_SHELL_REDACT_REGEX
ZSH

# --------------------------------------------------------------- record -----
zcheck record <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
export PI_SHELL_HISTORY_ENABLED=1
export PI_SHELL_HISTORY_MAX_ENTRIES=3
_pi-shell-session-id >/dev/null
sid=$PI_SHELL_SESSION_ID
[[ -n $sid ]] || fail "no session id"
[[ $sid =~ ^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$ ]] || fail "session id regex: $sid"

dir=$(_pi-shell-state-dir)
file="$dir/history/$sid.jsonl"

_pi-shell-record 0 'echo "hello" && ls \' || fail "record quoting failed"
_pi-shell-record 3 $'line1\nline2' || fail "record multiline failed"
_pi-shell-record 0 'ls -la' || fail "record plain failed"

[[ -f $file ]] || fail "history file not written"
n=$(wc -l <"$file" | tr -d ' ')
[[ $n == 3 ]] || fail "expected 3 lines, got $n"

node -e '
const fs = require("fs");
const [file, expCwd] = process.argv.slice(1);
const lines = fs.readFileSync(file, "utf8").split("\n").filter(Boolean);
const objs = lines.map((l) => JSON.parse(l));
for (const o of objs) {
  if (typeof o.ts !== "string" || typeof o.cwd !== "string" || typeof o.exit !== "number" || typeof o.cmd !== "string") {
    console.error("bad field types"); process.exit(1);
  }
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(o.ts)) { console.error("bad ts: " + o.ts); process.exit(1); }
  if (o.cwd !== expCwd) { console.error("bad cwd: " + o.cwd); process.exit(1); }
}
if (objs[0].cmd !== "echo \"hello\" && ls \\") { console.error("bad cmd0: " + JSON.stringify(objs[0].cmd)); process.exit(1); }
if (objs[0].exit !== 0 || objs[1].exit !== 3) { console.error("bad exit codes"); process.exit(1); }
if (objs[1].cmd !== "line1\nline2") { console.error("bad multiline cmd: " + JSON.stringify(objs[1].cmd)); process.exit(1); }
' "$file" "$PWD" || fail "record field validation failed"

# session metadata file
sfile="$dir/sessions/$sid.json"
[[ -f $sfile ]] || fail "session file not written"
node -e '
const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
for (const k of ["id", "name", "tty", "cwd", "updated"]) {
  if (typeof o[k] !== "string") { console.error("bad session field: " + k); process.exit(1); }
}
if (o.id !== process.argv[2]) { console.error("session id mismatch"); process.exit(1); }
' "$sfile" "$sid" || fail "session file validation failed"

# permissions: dir 700, files 600
perm_of() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null; }
[[ $(perm_of "$dir") == 700 ]] || fail "state dir not 700: $(perm_of "$dir")"
[[ $(perm_of "$file") == 600 ]] || fail "history file not 600: $(perm_of "$file")"
[[ $(perm_of "$sfile") == 600 ]] || fail "session file not 600: $(perm_of "$sfile")"

# history off => nothing written
PI_SHELL_HISTORY_ENABLED=0 _pi-shell-record 0 'should-not-appear' || fail "record with history off failed"
n2=$(wc -l <"$file" | tr -d ' ')
[[ $n2 == 3 ]] || fail "history off still wrote (lines: $n2)"

# retention purge: max=3, recording a 4th entry keeps the LAST 3
# entries were [a=quoting, b=multiline(exit 3), c=ls -la]; +rec-d -> [b,c,d]
_pi-shell-record 0 'rec-d' || fail "record d failed"
n3=$(wc -l <"$file" | tr -d ' ')
[[ $n3 == 3 ]] || fail "purge did not cap at 3 (lines: $n3)"
head -1 "$file" | grep -q '"exit":3' || fail "purge kept wrong entries (first line is not the exit-3 one)"
tail -1 "$file" | grep -q 'rec-d' || fail "purge dropped the newest entry"

# empty cmd => no-op
n4_before=$(wc -l <"$file" | tr -d ' ')
_pi-shell-record 0 "" || fail "record empty cmd failed"
n4=$(wc -l <"$file" | tr -d ' ')
[[ $n4 == "$n4_before" ]] || fail "empty cmd wrote a line"
ZSH

# ---------------------------------------------------------- session-id ------
zcheck session-id-cache <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
_pi-shell-session-id >/dev/null
s1=$PI_SHELL_SESSION_ID
[[ -n $s1 ]] || fail "empty session id"
s2=$(_pi-shell-session-id)
s3=$(_pi-shell-session-id)
[[ $s1 == "$s2" && $s2 == "$s3" ]] || fail "session id not stable: [$s1] [$s2] [$s3]"
[[ $s1 =~ ^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$ ]] || fail "session id regex: $s1"
ZSH

# @pi --session-id: stable + warning-free under a pty; fallback without tty.
if command -v script >/dev/null 2>&1; then
	script -q /dev/null sh -c \
		"'$repo/bin/@pi' --session-id >'$SANDBOX/sid.pty1' 2>'$SANDBOX/sid.pty1.err'; '$repo/bin/@pi' --session-id >'$SANDBOX/sid.pty2' 2>'$SANDBOX/sid.pty2.err'" >/dev/null 2>&1
	s1=$(cat "$SANDBOX/sid.pty1" 2>/dev/null)
	s2=$(cat "$SANDBOX/sid.pty2" 2>/dev/null)
	if [[ -n $s1 && $s1 == "$s2" ]]; then
		ts_ok "@pi --session-id stable under pty"
	else
		ts_bad "@pi --session-id stable under pty ([$s1] vs [$s2])"
	fi
	if printf '%s' "$s1" | grep -qE '^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'; then
		ts_ok "@pi --session-id matches pi session-id regex (pty)"
	else
		ts_bad "@pi --session-id regex (pty): [$s1]"
	fi
	if [[ ! -s $SANDBOX/sid.pty1.err && ! -s $SANDBOX/sid.pty2.err ]]; then
		ts_ok "@pi --session-id warning-free under pty"
	else
		ts_bad "@pi --session-id warned under pty: $(cat "$SANDBOX/sid.pty1.err" "$SANDBOX/sid.pty2.err")"
	fi
else
	ts_skip "@pi --session-id pty stability (script(1) unavailable)"
fi

out=$("$repo/bin/@pi" --session-id </dev/null 2>"$SANDBOX/sid.fb.err")
rc=$?
if [[ $rc -eq 0 ]]; then ts_ok "@pi --session-id fallback exits 0 without tty"; else ts_bad "@pi --session-id fallback exit $rc"; fi
if printf '%s' "$out" | grep -qE '^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'; then
	ts_ok "@pi fallback id matches regex: $out"
else
	ts_bad "@pi fallback id regex: [$out]"
fi
warns=$(grep -c 'pi-shell: warning' "$SANDBOX/sid.fb.err" 2>/dev/null || true)
if [[ $warns == 1 ]]; then
	ts_ok "@pi fallback emits exactly one stderr warning"
else
	ts_bad "@pi fallback warning count: $warns"
fi

# ------------------------------------------------------------ dispatcher ----
zcheck dispatcher <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
orig_pwd=$PWD

# status
out=$(pi-shell status)
[[ $out == *"session id"* && $out == *"state dir"* && $out == *"history"* ]] || fail "status output: $out"

# history status / on (warning BEFORE activation) / off
PI_SHELL_HISTORY_ENABLED=0
out=$(pi-shell history status)
[[ $out == *OFF* ]] || fail "history status should be OFF: $out"
errfile="$PI_SHELL_TEST_SANDBOX/hist-on.err"
pi-shell history on 2>"$errfile" >/dev/null
[[ ${PI_SHELL_HISTORY_ENABLED:-0} == 1 ]] || fail "history on did not enable"
[[ -s $errfile ]] || fail "history on did not print a security warning"
grep -qi 'warning' "$errfile" || fail "history on warning lacks the word 'warning'"
pi-shell history off >/dev/null
[[ ${PI_SHELL_HISTORY_ENABLED:-0} == 0 ]] || fail "history off did not disable"

# context needs history on + a recorded entry
pi-shell history on 2>/dev/null
_pi-shell-record 0 'dispatcher-cmd-test-42'
out=$(pi-shell context)
[[ $out == *dispatcher-cmd-test-42* ]] || fail "context missing entry: $out"
out=$(pi-shell context 0)
[[ $out == *"no commands"* ]] || fail "context 0 should show none: $out"
out=$(pi-shell context --all)
[[ $out == *dispatcher-cmd-test-42* ]] || fail "context --all missing entry: $out"
# cwd filter
cd /tmp
out=$(pi-shell context)
[[ $out == *"no commands"* ]] || fail "cwd filter leaked entries: $out"
cd "$orig_pwd"
# unknown/usage errors
pi-shell context badarg 2>/dev/null
[[ $? == 2 ]] || fail "context badarg should exit 2"

# forget
dir=$(_pi-shell-state-dir)
_pi-shell-session-id >/dev/null
sid=$PI_SHELL_SESSION_ID
[[ -n $sid && -f "$dir/history/$sid.jsonl" ]] || fail "expected history file before forget (sid=[$sid])"
out=$(pi-shell forget)
[[ ! -f "$dir/history/$sid.jsonl" ]] || fail "forget did not remove history"
out=$(pi-shell forget)
[[ $out == *"no history"* ]] || fail "forget twice should say no history: $out"
pi-shell forget --all
[[ ! -d $dir ]] || fail "forget --all did not remove state dir"
pi-shell history off 2>/dev/null

# help + unknown subcommand
out=$(pi-shell help)
[[ $out == *Usage* && $out == *history* ]] || fail "help output: $out"
pi-shell bogus-subcommand 2>/dev/null
[[ $? == 2 ]] || fail "unknown subcommand should exit 2"
ZSH

zcheck hook-flow <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
# Simulate the interactive hook flow (harness is non-interactive: no real
# precmd/preexec fire — call the thin hook envelopes directly).
pi-shell history on 2>/dev/null
_pi-shell-preexec "ls -la && echo done"
_pi-shell-precmd
sid=$PI_SHELL_SESSION_ID
[[ -n $sid ]] || fail "no session id after record"
file=$(_pi-shell-state-dir)/history/$sid.jsonl
[[ -f $file ]] || fail "hook flow did not record"
grep -q 'ls -la' "$file" || fail "hook flow recorded wrong cmd"
[[ -z ${PI_SHELL__PENDING_CMD+set} || -z $PI_SHELL__PENDING_CMD ]] || fail "pending cmd not cleared"
# preexec $2 fallback
_pi-shell-preexec "" "fallback-cmd-77"
_pi-shell-precmd
tail -1 "$file" | grep -q 'fallback-cmd-77' || fail "preexec \$2 fallback broken"
# empty command (first prompt) => no-op
n_before=$(wc -l <"$file" | tr -d ' ')
_pi-shell-precmd
n_after=$(wc -l <"$file" | tr -d ' ')
[[ $n_before == "$n_after" ]] || fail "empty cmd wrote a line"
ZSH

zcheck record-broken-latch <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
export PI_SHELL_HISTORY_ENABLED=1 PI_SHELL_SESSION_ID=broken-latch
: >"$PI_SHELL_TEST_SANDBOX/not-a-directory"
export PI_SHELL_STATE_DIR="$PI_SHELL_TEST_SANDBOX/not-a-directory/state"
errfile="$PI_SHELL_TEST_SANDBOX/broken.err"
_pi-shell-record 0 "test-cmd" 2>"$errfile" || true
_pi-shell-record 0 "test-cmd-2" 2>>"$errfile" || true
warns=$(grep -c 'warning' "$errfile" 2>/dev/null || true)
[[ $warns == 1 ]] || fail "expected exactly 1 warning, got ${warns:-0}"
[[ ${PI_SHELL_HISTORY_ENABLED} == 0 ]] || fail "history not disabled after persistent failure"
pi-shell history on 2>/dev/null
[[ -z ${PI_SHELL__RECORD_BROKEN+set} ]] || fail "latch not reset by history on"
ZSH

zcheck forget-guards <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
# forget --all refuses shallow/relative paths (hostile PI_SHELL_STATE_DIR)
PI_SHELL_STATE_DIR=/tmp pi-shell forget --all 2>&1 | grep -q 'refusing' || fail "shallow path not refused"
PI_SHELL_STATE_DIR=relative/pi pi-shell forget --all 2>&1 | grep -q 'refusing' || fail "relative path not refused"
# ... but deep paths are deletable
export PI_SHELL_STATE_DIR="$PI_SHELL_TEST_SANDBOX/deep/state/pi-shell"
mkdir -p "$PI_SHELL_STATE_DIR/history"
touch "$PI_SHELL_STATE_DIR/history/x.jsonl"
pi-shell forget --all >/dev/null 2>&1
[[ ! -d $PI_SHELL_STATE_DIR ]] || fail "deep state dir not removed"
ZSH

zcheck redact-fail-closed <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
# If redaction cannot run (mktemp fails => TMPDIR not a directory), the command
# must NOT be recorded (fail closed), never written unredacted.
export PI_SHELL_HISTORY_ENABLED=1 PI_SHELL_SESSION_ID=redaction-fail-closed
dir=$(_pi-shell-state-dir)
: >"$PI_SHELL_TEST_SANDBOX/not-a-tmpdir"
export TMPDIR="$PI_SHELL_TEST_SANDBOX/not-a-tmpdir"
_pi-shell-record 0 "must-not-be-recorded" 2>/dev/null || true
[[ ! -f "$dir/history/$PI_SHELL_SESSION_ID.jsonl" ]] || fail "recorded despite redaction failure"
ZSH

zcheck ask-delegation <<'ZSH'
fail() { print -u2 "FAIL: $*"; exit 1 }
source "$PI_SHELL_TEST_SCRIPT"
# stub @pi on PATH, ahead of everything
stubdir="$PI_SHELL_TEST_SANDBOX/stubbin"
mkdir -p "$stubdir"
cat >"$stubdir/@pi" <<STUB
#!/bin/sh
: > "$PI_SHELL_TEST_SANDBOX/ask.log"
for a in "\$@"; do printf '%s\n' "\$a" >> "$PI_SHELL_TEST_SANDBOX/ask.log"; done
STUB
chmod +x "$stubdir/@pi"
export PATH="$stubdir:$PATH"
unset PI_SHELL__BIN  # drop the cached binary resolution

pi-shell ask hello world || fail "ask failed"
line1=$(sed -n 1p "$PI_SHELL_TEST_SANDBOX/ask.log")
line2=$(sed -n 2p "$PI_SHELL_TEST_SANDBOX/ask.log")
[[ $line1 == hello && $line2 == world ]] || fail "ask passthrough wrong: [$line1] [$line2]"

pi-shell ask -n demo q || fail "ask -n failed"
line1=$(sed -n 1p "$PI_SHELL_TEST_SANDBOX/ask.log")
line2=$(sed -n 2p "$PI_SHELL_TEST_SANDBOX/ask.log")
line3=$(sed -n 3p "$PI_SHELL_TEST_SANDBOX/ask.log")
[[ $line1 == -n && $line2 == demo && $line3 == q ]] || fail "ask flag passthrough wrong"
ZSH

ts_summary "T2 zsh integration"