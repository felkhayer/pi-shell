#!/usr/bin/env bash
# T1 — installer: idempotent block management in a sandboxed .zshrc.
set -u
. "$(dirname -- "$0")/lib.sh"

repo=$(cd "$(dirname -- "$0")/.." && pwd -P)
ts_sandbox t1
trap ts_cleanup EXIT

zrc="$ZDOTDIR/.zshrc"
printf '# fake zshrc\nalias ll="ls -la"\n' >"$zrc"
cp "$zrc" "$SANDBOX/orig"

# --- install x2 => exactly one block, absolute valid paths ---
ts_run "install #1 exits 0" sh "$repo/bin/pi-shell-install" install
ts_run "install #2 exits 0 (idempotent)" sh "$repo/bin/pi-shell-install" install
ts_expect "exactly one block begin marker" "1" "$(grep -c '^# >>> pi-shell >>>$' "$zrc")"
ts_expect "exactly one block end marker" "1" "$(grep -c '^# <<< pi-shell <<<$' "$zrc")"
ts_contains "block exports absolute repo bin PATH" "$zrc" "export PATH=\"$repo/bin:"
ts_contains "block sources absolute pi-shell.zsh" "$zrc" ". \"$repo/shells/zsh/pi-shell.zsh\""
ts_run "referenced @pi exists+executable" test -x "$repo/bin/@pi"
ts_run "referenced zsh script exists" test -f "$repo/shells/zsh/pi-shell.zsh"

# --- functional: sourcing the installed block works in a sandboxed zsh ---
cat >"$SANDBOX/check-source.zsh" <<EOF
source "$zrc"
[[ -n \${PI_SHELL_LOADED:-} ]] || { print -u2 "not loaded"; exit 1 }
(( \$+functions[pi-shell] )) || { print -u2 "no dispatcher"; exit 1 }
EOF
if HOME="$HOME" ZDOTDIR="$ZDOTDIR" zsh -f "$SANDBOX/check-source.zsh" >/dev/null 2>&1; then
	ts_ok "installed block sources cleanly (PI_SHELL_LOADED + dispatcher)"
else
	ts_bad "installed block sources cleanly"
fi

# --- uninstall restores the original file exactly ---
ts_run "uninstall exits 0" sh "$repo/bin/pi-shell-install" uninstall
if cmp -s "$zrc" "$SANDBOX/orig"; then
	ts_ok "uninstall restores original .zshrc byte-for-byte"
else
	ts_bad "uninstall restores original .zshrc"
fi

# --- uninstall is idempotent ---
ts_run "uninstall #2 exits 0 (block absent)" sh "$repo/bin/pi-shell-install" uninstall
ts_run "uninstall #3 exits 0 (still absent)" sh "$repo/bin/pi-shell-install" uninstall

# --- --print prints the block without touching the file ---
cp "$zrc" "$SANDBOX/before-print"
out=$(sh "$repo/bin/pi-shell-install" --print 2>/dev/null)
printf '%s\n' "$out" >"$SANDBOX/print-out"
ts_contains "--print outputs begin marker" "$SANDBOX/print-out" "# >>> pi-shell >>>"
ts_contains "--print outputs end marker" "$SANDBOX/print-out" "# <<< pi-shell <<<"
ts_contains "--print uses absolute path" "$SANDBOX/print-out" "$repo/bin"
if cmp -s "$zrc" "$SANDBOX/before-print"; then
	ts_ok "--print does not modify .zshrc"
else
	ts_bad "--print does not modify .zshrc"
fi
out2=$(sh "$repo/bin/pi-shell-install" install --print 2>/dev/null)
ts_expect "install --print == --print" "$out" "$out2"

# --- status ---
sh "$repo/bin/pi-shell-install" status >"$SANDBOX/status1" 2>&1
ts_contains "status reports not installed" "$SANDBOX/status1" "not installed"
sh "$repo/bin/pi-shell-install" install >/dev/null 2>&1
sh "$repo/bin/pi-shell-install" status >"$SANDBOX/status2" 2>&1
ts_contains "status reports installed" "$SANDBOX/status2" "installed in"

# --- install creates .zshrc when missing ---
rm -f "$zrc"
ts_run "install with no .zshrc exits 0" sh "$repo/bin/pi-shell-install" install
ts_run "install created .zshrc" test -f "$zrc"
ts_expect "fresh .zshrc has one block" "1" "$(grep -c '^# >>> pi-shell >>>$' "$zrc")"

ts_summary "T1 installer"