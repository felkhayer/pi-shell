#!/usr/bin/env bash
# Adversarial regression checks for quoting, path guards, permissions and
# installer edge cases. Everything created here lives below $SANDBOX.
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
ts_sandbox adversarial
trap ts_cleanup EXIT
export PI_SHELL_TEST_SCRIPT="$repo/shells/zsh/pi-shell.zsh"
export PI_SHELL_TEST_SANDBOX="$SANDBOX"
export PI_SHELL_HOME="$repo"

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

# ---------------------------------------------------------- redaction -----
zcheck adversarial-redaction <<'ZSH'
source "$PI_SHELL_TEST_SCRIPT"
fail() { print -u2 "FAIL: $*"; exit 1 }
check_masked() {
	local input=$1 secret=$2 desc=$3 out
	out=$(printf '%s' "$input" | _pi-shell-redact) || fail "redact failed: $desc"
	[[ $out == *[redacted]* && $out != *"$secret"* ]] || fail "not masked ($desc): $out"
}
check_masked 'xoxa-abc123456789' 'abc123456789' 'xoxa'
check_masked 'xoxr-abc123456789' 'abc123456789' 'xoxr'
check_masked 'xoxs-abc123456789' 'abc123456789' 'xoxs'
check_masked 'passwd=hunter2' 'hunter2' 'passwd'
check_masked 'pwd=hunter2' 'hunter2' 'pwd'
check_masked 'secret=hunter2' 'hunter2' 'secret'
check_masked 'authorization: bearer abc123def456' 'abc123def456' 'lowercase bearer'
check_masked 'curl https://user:p%40ss@example.com/x' 'p%40ss' 'URL escaped password'
check_masked 'password="hunter 2"' 'hunter 2' 'double-quoted password'
check_masked "password='hunter 2'" 'hunter 2' 'single-quoted password'
check_masked 'mysql -p"Super Secret"' 'Super Secret' 'double-quoted -p'
check_masked "mysql -p'Super Secret'" 'Super Secret' 'single-quoted -p'
check_masked 'sshpass -p "hunter 2" ssh host' 'hunter 2' 'quoted sshpass password'
check_masked "curl -H 'Authorization: Bearer \"abc def\"'" 'abc def' 'quoted bearer value'
for safe in 'ls -la' 'git status' 'git --port=8080 status' 'ls --path=/tmp' \
	'echo --password' 'git --pretty=oneline status' 'git --password=; echo safe'; do
	out=$(printf '%s' "$safe" | _pi-shell-redact) || fail "safe redaction failed: $safe"
	[[ $out == "$safe" ]] || fail "false positive [$safe] => [$out]"
done
out=$(printf '%s' 'mysql -pSuperSecret123' | _pi-shell-redact)
[[ $out == *'[redacted]'* && $out != *SuperSecret123* ]] || fail "attached -p regressed"
out=$(printf '%s' 'sshpass -p hunter2 ssh host' | _pi-shell-redact)
[[ $out == *'[redacted]'* && $out != *hunter2* ]] || fail "separated sshpass -p regressed"
# A slash/newline payload used to turn the user regex into additional sed
# commands. It must be ignored before it can reach sed.
canary="$PI_SHELL_TEST_SANDBOX/sed-injection-canary"
rm -f "$canary"
export PI_SHELL_REDACT_REGEX=$(printf 'x/g/\nw %s\n#' "$canary")
out=$(printf 'x' | _pi-shell-redact 2>"$PI_SHELL_TEST_SANDBOX/sed-injection.err") || fail "injected regex crashed redaction"
[[ $out == x && ! -e $canary ]] || fail "user regex injected sed commands"
grep -qi 'invalid PI_SHELL_REDACT_REGEX' "$PI_SHELL_TEST_SANDBOX/sed-injection.err" || fail "unsafe user regex was not rejected"
unset PI_SHELL_REDACT_REGEX
ZSH

# ------------------------------------------------------- JSON and record ---
zcheck adversarial-json-record <<'ZSH'
source "$PI_SHELL_TEST_SCRIPT"
fail() { print -u2 "FAIL: $*"; exit 1 }
export PI_SHELL_STATE_DIR="$PI_SHELL_TEST_SANDBOX/json-state"
export PI_SHELL_HISTORY_ENABLED=1 PI_SHELL_SESSION_ID=json-session
umask 077
mkdir -p "$PI_SHELL_TEST_SANDBOX/cwd with spaces \"quote\""
cd "$PI_SHELL_TEST_SANDBOX/cwd with spaces \"quote\""
cmd="quote \" single ' dollar \$HOME backtick \`tick\` slash \\"$'\n'"next"$'\t'"Tab"$'\001'
[[ $cmd == *$'\001'* ]] || fail "test fixture lost its control character"
expected_cmd=${cmd/$'\001'/}
export PI_SHELL_EXPECT_CMD="$expected_cmd" PI_SHELL_EXPECT_CWD="$PWD"
_pi-shell-record 0 "$cmd" || fail "special command was not recorded"
umask 022
_pi-shell-record 4 $'trailing\n' || fail "trailing newline was not recorded"
_pi-shell-record 5 $'trailing-two\n\n' || fail "two trailing newlines were not recorded"
file="$PI_SHELL_STATE_DIR/history/json-session.jsonl"
node -e '
const fs = require("fs");
const lines = fs.readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean);
if (lines.length !== 3) throw new Error(`expected 3 JSONL lines, got ${lines.length}`);
const o = lines.map((line) => JSON.parse(line));
if (o[0].cmd !== process.env.PI_SHELL_EXPECT_CMD) throw new Error(`special cmd mismatch: ${JSON.stringify(o[0].cmd)}`);
if (o[0].cwd !== process.env.PI_SHELL_EXPECT_CWD) throw new Error("cwd mismatch");
if (o[1].cmd !== "trailing\n" || o[2].cmd !== "trailing-two\n\n") throw new Error("trailing newlines lost");
for (const e of o) if (typeof e.ts !== "string" || typeof e.exit !== "number") throw new Error("bad fields");
' "$file" || fail "JSONL/content validation failed"
perm_of() { stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"; }
for f in "$PI_SHELL_STATE_DIR" "$PI_SHELL_STATE_DIR/history" "$PI_SHELL_STATE_DIR/sessions"; do
	[[ $(perm_of "$f") == 700 ]] || fail "directory mode: $f"
done
for f in "$file" "$PI_SHELL_STATE_DIR/sessions/json-session.json"; do
	[[ $(perm_of "$f") == 600 ]] || fail "file mode: $f"
done
out=$(pi-shell context --all) || fail "context --all failed"
[[ $out == *'quote " single'* && $out == *trailing* ]] || fail "context lost special entries: $out"
out=$(pi-shell context) || fail "context cwd filter failed"
[[ $out == *'quote " single'* ]] || fail "quoted cwd was filtered out"
# Retention values are decimal, including 08/09, and invalid values fall back.
export PI_SHELL_HISTORY_MAX_ENTRIES=02
_pi-shell-record 6 retention-a || fail "retention 02 write failed"
_pi-shell-record 7 retention-b || fail "retention 02 second write failed"
[[ $(wc -l <"$file" | tr -d ' ') == 2 ]] || fail "retention 02 did not purge"
export PI_SHELL_HISTORY_MAX_ENTRIES=08
_pi-shell-record 8 retention-c || fail "decimal 08 retention write failed"
[[ $(wc -l <"$file" | tr -d ' ') == 3 ]] || fail "decimal 08 retention changed line count"
tail -1 "$file" | grep -q retention-c || fail "retention lost newest entry"
ZSH

# ------------------------------------------------------ path/session guards -
zcheck adversarial-path-guards <<'ZSH'
source "$PI_SHELL_TEST_SCRIPT"
fail() { print -u2 "FAIL: $*"; exit 1 }
for id in a A1 a.b_c-d; do
	_pi-shell-valid-session-id "$id" || fail "valid id rejected: $id"
done
for id in '' -a a- .a a. a/b ../evil 'a b' 'é'; do
	_pi-shell-valid-session-id "$id" && fail "invalid id accepted: $id"
done
export PI_SHELL_HISTORY_ENABLED=1 PI_SHELL_SESSION_ID='../../escaped'
export PI_SHELL_STATE_DIR="$PI_SHELL_TEST_SANDBOX/guard-state"
mkdir -p "$PI_SHELL_STATE_DIR/history" "$PI_SHELL_STATE_DIR/sessions"
rm -f "$PI_SHELL_TEST_SANDBOX/escaped.jsonl" "$PI_SHELL_TEST_SANDBOX/escaped.json"
_pi-shell-record 0 'must-not-escape' 2>/dev/null && fail "traversal session id was accepted"
[[ ! -e "$PI_SHELL_TEST_SANDBOX/escaped.jsonl" && ! -e "$PI_SHELL_TEST_SANDBOX/escaped.json" ]] || fail "traversal wrote outside state"
# A pre-existing but incomplete state directory must be repaired.
pi-shell history on >/dev/null 2>&1
export PI_SHELL_SESSION_ID=valid-session PI_SHELL_STATE_DIR="$PI_SHELL_TEST_SANDBOX/incomplete-state"
mkdir -p "$PI_SHELL_STATE_DIR"
_pi-shell-record 0 'repaired-state' || fail "incomplete state dir was not repaired"
[[ -f "$PI_SHELL_STATE_DIR/history/valid-session.jsonl" ]] || fail "repaired history missing"
# State-directory and history-file symlinks must fail closed.
outside="$PI_SHELL_TEST_SANDBOX/symlink-outside"
link_state="$PI_SHELL_TEST_SANDBOX/symlink-state"
mkdir -p "$outside" "$link_state/sessions"
chmod 755 "$outside"
ln -s "$outside" "$link_state/history"
pi-shell history on >/dev/null 2>&1
export PI_SHELL_SESSION_ID=symlink-session PI_SHELL_STATE_DIR="$link_state"
_pi-shell-record 0 'symlink-canary' 2>/dev/null && fail "symlinked state dir was written"
[[ ! -e "$outside/symlink-session.jsonl" ]] || fail "symlinked state dir wrote outside"
mode=$(stat -f '%Lp' "$outside" 2>/dev/null || stat -c '%a' "$outside")
[[ $mode == 755 ]] || fail "symlinked state dir chmodded its target"
file_link_state="$PI_SHELL_TEST_SANDBOX/symlink-file-state"
mkdir -p "$file_link_state/history" "$file_link_state/sessions"
printf 'original\n' >"$PI_SHELL_TEST_SANDBOX/symlink-target.jsonl"
cp "$PI_SHELL_TEST_SANDBOX/symlink-target.jsonl" "$PI_SHELL_TEST_SANDBOX/symlink-target.orig"
ln -s "$PI_SHELL_TEST_SANDBOX/symlink-target.jsonl" "$file_link_state/history/symlink-session.jsonl"
pi-shell history on >/dev/null 2>&1
export PI_SHELL_STATE_DIR="$file_link_state"
_pi-shell-record 0 'symlink-file-canary' 2>/dev/null && fail "symlinked history file was written"
cmp -s "$PI_SHELL_TEST_SANDBOX/symlink-target.jsonl" "$PI_SHELL_TEST_SANDBOX/symlink-target.orig" || fail "symlinked history target changed"
# An invalid inherited id is never used for a path.
export PI_SHELL_SESSION_ID='bad/id'
sid=$(_pi-shell-session-id 2>/dev/null) || fail "could not replace invalid inherited id"
[[ $sid =~ ^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$ && $sid != 'bad/id' ]] || fail "invalid inherited id survived: $sid"
# Stub rm: these guards must refuse before any destructive command.
rm() { print -r -- "$*" >>"$PI_SHELL_TEST_SANDBOX/rm-calls"; }
: >"$PI_SHELL_TEST_SANDBOX/rm-calls"
for d in /tmp /tmp/.. // relative/pi "$PI_SHELL_HOME" "$HOME" "$HOME/.pi" "$HOME/.pi/agent" "${PI_SHELL_HOME:A:h}"; do
	PI_SHELL_STATE_DIR=$d pi-shell forget --all >/dev/null 2>&1 && fail "unsafe forget path accepted: $d"
done
[[ ! -s "$PI_SHELL_TEST_SANDBOX/rm-calls" ]] || fail "unsafe forget reached rm"
safe="$PI_SHELL_TEST_SANDBOX/forget-safe/deep/state"
mkdir -p "$safe"
PI_SHELL_STATE_DIR="$safe/../state" pi-shell forget --all >/dev/null 2>&1 || fail "safe canonical forget failed"
grep -q 'forget-safe/deep/state' "$PI_SHELL_TEST_SANDBOX/rm-calls" || fail "safe canonical path not passed to rm"
ZSH

# ------------------------------------------------ simulated tty/boot salt ---
stubdir="$SANDBOX/session-bin"
mkdir -p "$stubdir"
cat >"$stubdir/tty" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_TTY:-not a tty}"
EOF
cat >"$stubdir/sysctl" <<'EOF'
#!/bin/sh
[ "${FAKE_BOOT:-absent}" = absent ] && exit 1
printf '%s\n' "$FAKE_BOOT"
EOF
chmod +x "$stubdir/tty" "$stubdir/sysctl"
sid_regex='^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'
out=$(env PATH="$stubdir:$PATH" FAKE_TTY=/dev/ttys001 FAKE_BOOT=absent PI_SHELL_SHELL_PID=1234 "$repo/bin/@pi" --session-id 2>"$SANDBOX/sid-no-boot.err")
ts_expect "session id without boot salt" 'ttys001-1234' "$out"
out=$(env PATH="$stubdir:$PATH" FAKE_TTY=/dev/ttys001 FAKE_BOOT=ABCDEF12-1234 PI_SHELL_SHELL_PID=1234 "$repo/bin/@pi" --session-id 2>"$SANDBOX/sid-boot.err")
ts_expect "session id with boot salt" 'ttys001-1234-ABCDEF12' "$out"
out=$(env PATH="$stubdir:$PATH" FAKE_TTY='not a tty' FAKE_BOOT=absent PI_SHELL_SHELL_PID=1234 "$repo/bin/@pi" --session-id 2>"$SANDBOX/sid-bogus.err")
if printf '%s' "$out" | grep -qE "$sid_regex"; then
	ts_ok "bogus tty fallback is regex-valid"
else
	ts_bad "bogus tty fallback is invalid: $out"
fi
out=$(env PATH="$stubdir:$PATH" FAKE_TTY=/dev/-bad FAKE_BOOT=absent PI_SHELL_SHELL_PID=1234 "$repo/bin/@pi" --session-id 2>"$SANDBOX/sid-badchar.err")
if printf '%s' "$out" | grep -qE "$sid_regex"; then
	ts_ok "sanitized bogus tty fallback is regex-valid"
else
	ts_bad "sanitized bogus tty fallback is invalid: $out"
fi
for ttyval in /dev/ /dev// /dev/null; do
	out=$(env PATH="$stubdir:$PATH" FAKE_TTY="$ttyval" FAKE_BOOT=absent PI_SHELL_SHELL_PID=1234 "$repo/bin/@pi" --session-id 2>"$SANDBOX/sid-device.err")
	ts_expect "non-terminal device $ttyval uses fallback" 'pi-1234' "$out"
done

# ------------------------------------------------------- @pi argv quoting ---
argvbin="$SANDBOX/argv-bin"
mkdir -p "$argvbin"
cat >"$argvbin/pi" <<'EOF'
#!/usr/bin/env node
const fs = require("fs");
const env = {};
for (const [k, v] of Object.entries(process.env)) if (k.startsWith("PI_SHELL_")) env[k] = v;
fs.writeFileSync(process.env.PI_SHELL_STUB_LOG, JSON.stringify({ args: process.argv.slice(2), env }));
EOF
cat >"$argvbin/tick" <<'EOF'
#!/bin/sh
printf 'executed\n' >>"$PI_SHELL_TEST_SANDBOX/backtick-canary"
EOF
chmod +x "$argvbin/pi" "$argvbin/tick"
export PI_SHELL_PI_BIN="$argvbin/pi" PI_SHELL_STUB_LOG="$SANDBOX/argv.json"
export PI_SHELL_STATE_DIR="$SANDBOX/argv-state" PATH="$argvbin:$PATH"
prompt="quote \" single ' dollar \$HOME backtick \`tick\` slash \\"$'\n'"next"$'\t'"Tab"$'\001'
"$repo/bin/@pi" "$prompt"
EXPECTED="$prompt" node -e '
const x = JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG, "utf8"));
if (x.args.at(-1) !== process.env.EXPECTED) throw new Error(`prompt mismatch: ${JSON.stringify(x.args.at(-1))}`);
if (x.args.at(-2) !== "--") throw new Error("missing -- before prompt");
' && ts_ok "@pi preserves quotes, dollar, backticks, backslash, newline and tab" || ts_bad "@pi special prompt quoting"
[[ ! -e "$SANDBOX/backtick-canary" ]] && ts_ok "@pi does not evaluate prompt backticks" || ts_bad "@pi evaluated prompt backticks"
FAKE_TTY=/dev/null FAKE_BOOT=absent PATH="$stubdir:$PATH" "$repo/bin/@pi" q 2>"$SANDBOX/tty-env.err"
node -e 'const x=JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG,"utf8")); if(x.env.PI_SHELL_TTY!=="") throw new Error(`bad tty env: ${x.env.PI_SHELL_TTY}`)' \
	&& ts_ok "@pi exports an empty PI_SHELL_TTY for a non-terminal device" \
	|| ts_bad "@pi exported a non-terminal PI_SHELL_TTY"
atpi_outside="$SANDBOX/atpi-symlink-outside"
atpi_link="$SANDBOX/atpi-symlink-state"
mkdir -p "$atpi_outside"
chmod 755 "$atpi_outside"
ln -s "$atpi_outside" "$atpi_link"
PI_SHELL_STATE_DIR="$atpi_link" "$repo/bin/@pi" q 2>"$SANDBOX/atpi-symlink.err"
if [ ! -e "$atpi_outside/history" ] && [ "$(stat -f '%Lp' "$atpi_outside" 2>/dev/null || stat -c '%a' "$atpi_outside")" = 755 ]; then
	ts_ok "@pi does not follow a symlinked state dir"
else
	ts_bad "@pi followed a symlinked state dir"
fi
"$repo/bin/@pi" "" foo "" bar
EXPECTED=' foo  bar' node -e '
const x = JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG, "utf8"));
if (x.args.at(-1) !== process.env.EXPECTED) throw new Error(JSON.stringify(x.args.at(-1)));
' && ts_ok "@pi preserves empty prompt arguments" || ts_bad "@pi empty prompt argument joining"
raw='demo name!$`tick`'
PI_SHELL_SESSION_NAME="$raw" "$repo/bin/@pi" q
env_name=$(node -e 'const x=JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG,"utf8")); console.log(x.args[x.args.indexOf("--name")+1])')
"$repo/bin/@pi" -n "$raw" q
cli_name=$(node -e 'const x=JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG,"utf8")); console.log(x.args[x.args.indexOf("--name")+1])')
ts_expect "environment session name uses CLI sanitization" "$cli_name" "$env_name"
"$repo/bin/@pi" -n 'bad/name' q
bad_name=$(node -e 'const x=JSON.parse(require("fs").readFileSync(process.env.PI_SHELL_STUB_LOG,"utf8")); console.log(x.args[x.args.indexOf("--name")+1])')
ts_expect "forbidden name characters are sanitized" 'pi-bad-name' "$bad_name"
if "$repo/bin/@pi" -n '---' q >/dev/null 2>&1; then
	ts_bad "empty sanitized session name was accepted"
else
	ts_ok "empty sanitized session name is rejected"
fi

# ------------------------------------------------------------ installer ----
install_env() {
	env HOME="$1/home" ZDOTDIR="$1/zdot" PI_SHELL_HOME="$repo" \
		sh "$repo/bin/pi-shell-install" "${@:2}"
}
case_dir="$SANDBOX/installer-no-newline"
mkdir -p "$case_dir/home" "$case_dir/zdot"
printf 'alias ll="ls -la"' >"$case_dir/zdot/.zshrc"
cp "$case_dir/zdot/.zshrc" "$case_dir/orig"
ts_run "adversarial installer install #1" install_env "$case_dir" install
ts_run "adversarial installer install #2" install_env "$case_dir" install
ts_run "adversarial installer install #3" install_env "$case_dir" install
ts_expect "adversarial installer remains idempotent" '1 1' "$(grep -c '^# >>> pi-shell >>>$' "$case_dir/zdot/.zshrc") $(grep -c '^# <<< pi-shell <<<$' "$case_dir/zdot/.zshrc")"
ts_run "adversarial installer uninstall" install_env "$case_dir" uninstall
if cmp -s "$case_dir/zdot/.zshrc" "$case_dir/orig"; then
	ts_ok "adversarial installer restores no-final-newline zshrc"
else
	ts_bad "adversarial installer changed no-final-newline zshrc"
fi
ts_run "adversarial installer reinstall" install_env "$case_dir" install
ts_run "adversarial installer second uninstall" install_env "$case_dir" uninstall
if cmp -s "$case_dir/zdot/.zshrc" "$case_dir/orig"; then
	ts_ok "adversarial installer uninstall/reinstall cycle"
else
	ts_bad "adversarial installer reinstall cycle differs"
fi
for kind in missing-end nested; do
	case_dir="$SANDBOX/installer-$kind"
	mkdir -p "$case_dir/home" "$case_dir/zdot"
	case $kind in
	missing-end) printf 'before\n# >>> pi-shell >>>\nold\nafter-user\n' >"$case_dir/zdot/.zshrc" ;;
	nested) printf 'before\n# >>> pi-shell >>>\n# >>> pi-shell >>>\n# <<< pi-shell <<<\nafter\n' >"$case_dir/zdot/.zshrc" ;;
	multiple) printf '# >>> pi-shell >>>\n# <<< pi-shell <<<\nmid\n# >>> pi-shell >>>\n# <<< pi-shell <<<\n' >"$case_dir/zdot/.zshrc" ;;
	esac
	cp "$case_dir/zdot/.zshrc" "$case_dir/orig"
	if install_env "$case_dir" install >/dev/null 2>&1; then
		ts_bad "corrupted markers accepted ($kind)"
	elif cmp -s "$case_dir/zdot/.zshrc" "$case_dir/orig"; then
		ts_ok "corrupted markers refused without data loss ($kind)"
	else
		ts_bad "corrupted markers damaged zshrc ($kind)"
	fi
done
# If .zshrc was absent, uninstall restores its absence, including after a
# second install cycle.
case_dir="$SANDBOX/installer-absent"
mkdir -p "$case_dir/home" "$case_dir/zdot"
ts_run "absent zshrc install" install_env "$case_dir" install
ts_run "absent zshrc uninstall" install_env "$case_dir" uninstall
if [ ! -e "$case_dir/zdot/.zshrc" ]; then
	ts_ok "absent zshrc restored after uninstall"
else
	ts_bad "absent zshrc became an empty file"
fi
ts_run "absent zshrc reinstall" install_env "$case_dir" install
ts_run "absent zshrc second uninstall" install_env "$case_dir" uninstall
if [ ! -e "$case_dir/zdot/.zshrc" ]; then
	ts_ok "absent zshrc restored after reinstall cycle"
else
	ts_bad "absent zshrc reinstall cycle left a file"
fi
# A marker inside a user command is not a managed block.
case_dir="$SANDBOX/installer-marker-in-comment"
mkdir -p "$case_dir/home" "$case_dir/zdot"
printf 'echo "# >>> pi-shell >>>"\n' >"$case_dir/zdot/.zshrc"
cp "$case_dir/zdot/.zshrc" "$case_dir/orig"
ts_run "marker in user command uninstall" install_env "$case_dir" uninstall
if cmp -s "$case_dir/zdot/.zshrc" "$case_dir/orig"; then
	ts_ok "marker in user command is left untouched"
else
	ts_bad "marker in user command was removed"
fi
install_env "$case_dir" status >"$case_dir/status" 2>&1
if grep -q 'not installed' "$case_dir/status"; then
	ts_ok "status ignores marker in user command"
else
	ts_bad "status false-positive on marker in user command"
fi
# Multiple well-formed blocks are valid input: collapse them to one and
# preserve all user lines on uninstall.
case_dir="$SANDBOX/installer-multiple-valid"
mkdir -p "$case_dir/home" "$case_dir/zdot"
printf 'before\n# >>> pi-shell >>>\nold-one\n# <<< pi-shell <<<\nmid\n# >>> pi-shell >>>\nold-two\n# <<< pi-shell <<<\nafter\n' >"$case_dir/zdot/.zshrc"
printf 'before\nmid\nafter\n' >"$case_dir/expected"
ts_run "multiple valid blocks installer" install_env "$case_dir" install
ts_expect "multiple valid blocks collapse" '1 1' "$(grep -c '^# >>> pi-shell >>>$' "$case_dir/zdot/.zshrc") $(grep -c '^# <<< pi-shell <<<$' "$case_dir/zdot/.zshrc")"
ts_run "multiple valid blocks uninstall" install_env "$case_dir" uninstall
if cmp -s "$case_dir/zdot/.zshrc" "$case_dir/expected"; then
	ts_ok "multiple valid blocks preserve user content"
else
	ts_bad "multiple valid blocks lost user content"
fi
case_dir="$SANDBOX/installer-zdot"
mkdir -p "$case_dir/home" "$case_dir/zdot"
printf 'home\n' >"$case_dir/home/.zshrc"
printf 'zdot\n' >"$case_dir/zdot/.zshrc"
ts_run "ZDOTDIR installer" install_env "$case_dir" install
ts_expect "ZDOTDIR takes precedence" '1 0' "$(grep -c 'pi-shell >>>' "$case_dir/zdot/.zshrc") $(grep -c 'pi-shell >>>' "$case_dir/home/.zshrc")"
case_dir="$SANDBOX/installer-missing-dir"
mkdir -p "$case_dir/home"
env HOME="$case_dir/home" ZDOTDIR="$case_dir/missing" PI_SHELL_HOME="$repo" sh "$repo/bin/pi-shell-install" status >/dev/null 2>&1
[[ ! -d "$case_dir/missing" ]] && ts_ok "status does not create ZDOTDIR" || ts_bad "status created ZDOTDIR"
env HOME="$case_dir/home" ZDOTDIR="$case_dir/missing-uninstall" PI_SHELL_HOME="$repo" sh "$repo/bin/pi-shell-install" uninstall >/dev/null 2>&1
[[ ! -d "$case_dir/missing-uninstall" ]] && ts_ok "uninstall does not create ZDOTDIR" || ts_bad "uninstall created ZDOTDIR"
# A real path containing spaces must be sourceable after installation.
special="$SANDBOX/repo with spaces"
mkdir -p "$special/bin" "$special/shells/zsh" "$SANDBOX/installer-space/home" "$SANDBOX/installer-space/zdot"
cp "$repo/bin/@pi" "$repo/bin/pi-shell-install" "$special/bin/"
cp "$repo/shells/zsh/pi-shell.zsh" "$special/shells/zsh/"
printf 'before\n' >"$SANDBOX/installer-space/zdot/.zshrc"
env HOME="$SANDBOX/installer-space/home" ZDOTDIR="$SANDBOX/installer-space/zdot" PI_SHELL_HOME="$special" sh "$repo/bin/pi-shell-install" install >/dev/null 2>&1
if env -u PI_SHELL_HOME ZRC="$SANDBOX/installer-space/zdot/.zshrc" zsh -f -c 'source "$ZRC"; [[ -n ${PI_SHELL_LOADED:-} ]] && [[ ${commands[@pi]:-} == "$PI_SHELL_HOME/bin/@pi" ]]' >/dev/null 2>&1; then
	ts_ok "installer sources a repo path containing spaces"
else
	ts_bad "installer failed with repo path containing spaces"
fi

ts_summary "T4b adversarial"
