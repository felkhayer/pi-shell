# pi-shell — terminal integration for [pi](https://github.com/earendil-works/pi-coding-agent)

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![zsh 5+](https://img.shields.io/badge/zsh-5%2B-green.svg)](#installation)
[![platform macOS | Linux](https://img.shields.io/badge/platform-macOS%20%7C%20Linux-lightgrey.svg)](#known-limitations-v1)

A terminal integration for `pi`, inspired by goose: ask pi from your shell with
`@pi "question"`, capture an **opt-in**, redacted command history, and inject that
context into your pi sessions — all without zle, without prompt wrappers, and
without magic: one POSIX binary, one sourceable zsh script, one pi extension.

```console
$ @pi "why does this test fail?"
$ pi-shell history on        # opt-in: redacted capture of shell history
$ pi-shell context 20        # last 20 commands of this terminal
$ pi --pi-shell-context      # pi session with shell context injected at startup
```

## Architecture

```
┌────────────────────────── shell (interactive zsh) ─────────────────────────┐
│                                                                            │
│  preexec ──▶ _pi-shell-preexec (stores the command)                        │
│  precmd  ──▶ _pi-shell-precmd  (local rc=$? as the FIRST statement)        │
│                 │  only when history is on                                 │
│                 ▼                                                          │
│          _pi-shell-record ──▶ _pi-shell-redact (sed -E via stdin)          │
│                 │                └▶ _pi-shell-json-escape (manual, pure zsh)│
│                 ▼                                                          │
│  $PI_SHELL_STATE_DIR/history/<session-id>.jsonl   (0600, retention 2000)   │
│  $PI_SHELL_STATE_DIR/sessions/<session-id>.json   (0600, atomic write)     │
│                                                                            │
│  @pi "question" ──▶ exec pi --session-id <id> [-n NAME] [--pi-shell-context]│
│                     -p -- "question" </dev/null                            │
└──────────────────────────────────┬─────────────────────────────────────────┘
                                   │  contract env: PI_SHELL_INTEGRATION,
                                   │  PI_SHELL_SESSION_ID, PI_SHELL_STATE_DIR, …
                                   ▼
┌────────────────────────────── pi extension ────────────────────────────────┐
│  session_start : TUI status bar ; if --pi-shell-context + integration      │
│                  detected → sendMessage(customType "pi-shell/context",     │
│                  triggerTurn:false) with the last 20 commands              │
│  shell_context : LLM tool — reads the history (cwd-filtered by default)    │
│  /term-setup   : prints the instructions (NEVER writes files)              │
└────────────────────────────────────────────────────────────────────────────┘
```

Pieces:

| Path | Role |
|---|---|
| `bin/@pi` | POSIX sh launcher: per-shell session id, contract env, `--` + `</dev/null` |
| `shells/zsh/pi-shell.zsh` | Hooks, opt-in redacted history, `pi-shell` dispatcher |
| `bin/pi-shell-install` | Idempotent `.zshrc` block installer |
| `extensions/pi-shell/` | Pi extension: flag, `shell_context` tool, `/term-setup`, status bar |
| `test/` | Sandboxed suites T1→T4 + orchestrator |

## Installation

```sh
./bin/pi-shell-install install && exec zsh
```

This adds an idempotent block between `# >>> pi-shell >>>` / `# <<< pi-shell <<<`
in `${ZDOTDIR:-$HOME}/.zshrc` (PATH export + script sourcing). The pi extension
is **optional** (it adds the flag and the tool):

```sh
pi install ./extensions/pi-shell        # or: pi -e ./extensions/pi-shell (trial)
```

`pi-shell-install status` shows the state; `uninstall` removes the block
(idempotent, exit 0 even when absent); `--print` prints the block without
writing anything.

**Safety**: the installer only adds/removes its own block in `.zshrc`. Nothing
else is ever touched. Re-run `install` after moving the repo (the block's paths
are absolute).

## Usage

### `@pi` — from any shell

```sh
@pi "explain this stacktrace"           # zsh, bash, fish… (binary on the PATH)
@pi -n debug "named session"            # pi session name (stored as pi-debug)
@pi -m local:off "quick question"       # per-call model + effort (pi syntax: name[:effort])
@pi --fresh "ephemeral question"        # in-memory session (--no-session)
@pi -- -flag-as-prompt                  # `--` stops option parsing
PI_SHELL_CONTEXT=1 @pi "with context"   # injects shell history (extension required)
PI_SHELL_MODEL=local:off @pi "…"        # default model for ALL @pi invocations
@pi --session-id                        # prints the computed session id, no pi call
```

- The prompt is joined with spaces; pi's exit code is propagated as-is; stdin is
  neutralized (`</dev/null`), stdout belongs to pi.
- **`@file` in a prompt = file inclusion by pi** (pi's `@path` feature):
  `@pi "fix @src/main.ts"` includes the file. Documented, intentional.
- Each invocation reopens/creates the pi session of the current cwd
  (`--session-id`): continuity comes from the id, not from a daemon. `--fresh`
  is the escape hatch if compacting a long session gets too expensive.

### Per-invocation model/effort — the "fast local model" case

`-m MODEL[:effort]` (or `PI_SHELL_MODEL`, read **only** by `@pi`) selects the
model for the shell query, using pi's native syntax (`name`, `provider/name`,
effort suffix `:off|:minimal|…|:max`):

```sh
# In ~/.zshrc (or the pi-shell block): instant answers, zero cloud dependency
export PI_SHELL_MODEL=local:off
@pi "what port does the server use?"   # → local model `local`, effort off
pi                                     # → unchanged: your defaultModel cloud model
```

`PI_SHELL_MODEL` is a wrapper variable, not a pi one: an interactive `pi` session
(or any other process) ignores it and keeps the settings' `defaultModel` /
`defaultProvider`. `-m` wins over `PI_SHELL_MODEL`. The value is validated (no
space, must not start with `-`); an invalid `PI_SHELL_MODEL` is ignored with a
warning, an invalid `-m` exits with an error (2).

### `pi-shell` — dispatcher (pure zsh, offline except `ask`)

| Subcommand | Effect |
|---|---|
| `ask <prompt…>` | Delegates to `@pi` (flags accepted: `-n NAME`, `-m MODEL`, `--fresh`, `--`) |
| `history on\|off\|status` | Opt-in capture; `on` shows a warning **before** enabling |
| `context [n] [--all]` | Last n redacted commands (default 10), filtered by current cwd |
| `status` | Session id, tty, name, cwd, history on/off, command count, state dir |
| `forget [--all]` | Deletes the current session's history (or the whole state dir) |
| `help` | Usage |

`history on` enables capture **at runtime** (the hooks are already registered;
they test the variable on every command).

### Per-terminal sessions

The session id is `san(tty)-<shell-pid>-<boot-salt 8>` (e.g.
`ttys003-48151-603DF12B`):

- **per shell**: each terminal/window gets its own session;
- **no post-reboot resurrection**: the boot salt (`kern.bootuuid` /
  `boot_id`) changes on reboot;
- `cd` does **not** change the id (the shell carries it), but pi files its
  sessions per cwd: after a `cd`, `@pi` opens a **new pi session** (same shell
  history file). `pi-shell context --all` shows commands recorded from other
  directories.

## Environment variables

| Variable | Direction | Effect |
|---|---|---|
| `PI_SHELL_PI_BIN` | shell → `@pi` | Pi binary to use (default: `pi` from PATH) |
| `PI_SHELL_CONTEXT` | shell → `@pi` | `1` → adds `--pi-shell-context` (extension required) |
| `PI_SHELL_MODEL` | shell → `@pi` | Default model for `@pi` invocations (pi syntax: `name`, `provider/name[:effort]`, e.g. `local:off`); `-m` wins; **ignored by `pi` outside `@pi`** |
| `PI_SHELL_SHELL_PID` | zsh → `@pi` | The shell's `$$` (exported by the zsh script): stable id across `$()` subshells |
| `PI_SHELL_HOME` | both | Repo root (default: deduced from the scripts' location) |
| `PI_SHELL_STATE_DIR` | both | State dir (default: `${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell`) |
| `XDG_STATE_HOME` | both | Base of the default state dir |
| `PI_SHELL_HISTORY_ENABLED` | zsh | `1`/`0` — opt-in capture (default `0`); driven by `pi-shell history on/off` |
| `PI_SHELL_HISTORY_MAX_ENTRIES` | zsh | Per-session retention (default `2000`, `tail -n` purge on write) |
| `PI_SHELL_REDACT_REGEX` | zsh | **Extra** sed ERE for redaction (no `/` or newline in the pattern; warning + ignored if invalid) |
| `PI_SHELL_SESSION_NAME` | zsh → `@pi` | Default session name; sanitized like `-n`, stored as `pi-<name>` |
| `PI_SHELL_INTEGRATION` | `@pi` → pi | `1` — marks the integration as active (contract env) |
| `PI_SHELL_SESSION_ID` | `@pi` → pi | Session id (contract env) |
| `PI_SHELL_TTY` | `@pi` → pi | The shell's tty (contract env) |
| `PI_SHELL_CWD` | `@pi` → pi | Cwd at invocation time (contract env) |

## State & history security

- **Strict opt-in**: nothing is written until `pi-shell history on` has been
  typed (a security warning is displayed at that point). Disable:
  `pi-shell history off`; delete: `pi-shell forget [--all]`.
- **Permissions**: state dir `0700` (created under `umask 077`), files `0600`,
  atomic writes (tmp + mv) for `sessions/*.json`.
- **Format**: `history/<sid>.jsonl` — one line
  `{"ts":"<ISO8601>","cwd":"…","exit":<int>,"cmd":"<redacted>"}`;
  `sessions/<sid>.json` — `{"id","name","tty","cwd","updated"}`.
- **Redaction = NON-exhaustive heuristic** (`sed -E` via stdin, never shell
  injection; sed failure = **fail closed**, the command is not recorded).
  Patterns covered (v1): `sk-…`, `ghp_…`, `github_pat_…`, `glpat-…`,
  `AKIA…`/`ASIA…`, `xox[baprs]-…`, `hf_…`, `npm_…`, `AIza…`,
  `-----BEGIN…PRIVATE KEY-----…` markers, URL credentials `://user:pass@`,
  `Authorization: Bearer …`, `(password|token|secret|api[_-]?key|passwd|pwd)[= ]…`,
  glued `-p<secret>` (`mysql -pX`) and `sshpass -p X`.
- **Not covered (known)**: uppercase values (`TOKEN=…`), multi-line PEM key
  bodies (only the markers are redacted), JWT, connection strings of other
  formats, base64-encoded secrets, anything that does not match the patterns
  above. **Redaction is an aid, not a guarantee.**
- **Pi sessions themselves are never redacted**: prompts/outputs stored by pi in
  `~/.pi/agent/sessions` are out of scope. Do not capture history in contexts
  where you paste secrets.

## Known limitations (v1)

- **No bash/fish hooks**: the `@pi` binary works everywhere (it is the core),
  but history capture and the `pi-shell` dispatcher are zsh. Bash port below.
- **No Windows** (tty/`script`/zsh assume Unix; macOS + Linux tested).
- `cd` = new pi session (same shell history) — see *Per-terminal sessions*.
- `@file` in a prompt = inclusion by pi (feature, not a bug).
- Cost/latency: each `@pi` reopens the cwd session (compaction possible) →
  `--fresh` as escape hatch.
- `$PPID`/`PI_SHELL_SHELL_PID`: inside a pipeline or subshell, the id may point
  at another shell — the zsh integration exports `PI_SHELL_SHELL_PID` to
  minimize this case.
- The precmd/preexec hooks are not exercised under real interactive conditions
  by the harness (non-interactive): the functions are tested directly, the hooks
  are thin wrappers (accepted for v1).
- **Pi 1.11.0 parser**: a registered flag placed right before a prompt swallows
  it as the flag's value (`pi --pi-shell-context "prompt"` → the prompt becomes
  the flag value, empty run). Use `pi -p --pi-shell-context -- "prompt"` (the
  `--` protects the prompt). `@pi` always emits a safe order (flag before `-p`,
  prompt after `--`).

## Deactivation

```sh
pi-shell history off          # stops capture (current shell)
pi-shell forget               # deletes the current session's history
pi-shell forget --all         # deletes the whole state dir
./bin/pi-shell-install uninstall   # removes the .zshrc block
pi remove pi-shell            # uninstalls the pi extension (if installed via pi install)
rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell"   # manual purge
```

## Bash port (sketch, same contract)

The data contract is zsh-independent: any shell can write the same JSONL/JSON
and call `@pi`.

```sh
# bash — PROMPT_COMMAND + bind -x, same contract as the zsh hook
export PI_SHELL_STATE_DIR="${PI_SHELL_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell}"
_pi_bash_record() {  # called from PROMPT_COMMAND with the exit code
  local rc=$? cmd="$PI_BASH__PENDING_CMD"
  [ "${PI_SHELL_HISTORY_ENABLED:-0}" = 1 ] && [ -n "$cmd" ] || return 0
  # redaction via sed -E stdin (same rules), manual JSON escaping (sed/awk),
  # then JSONL append + retention purge — identical to _pi-shell-record.
  …
}
export PROMPT_COMMAND='_pi_bash_record'
# command capture: PS0 or bind -x '"\n": _pi_bash_preexec "$READLINE_LINE"'
```

Points of attention: `PS0` (bash 4.4+) or `bind -x` for the running command,
JSON escaping without jq, and `@pi --session-id` with a stable shell PID
(equivalent of `PI_SHELL_SHELL_PID`).

## Tests

```sh
bash test/run.sh
```

Sandboxed suites (each suite creates its own `mktemp -d`; HOME/ZDOTDIR/
`PI_SHELL_STATE_DIR` never touch the real environment):

For T4, the required credentials are copied into a temporary agent-dir; no pi
call ever restores the real `HOME`.

| Suite | Contents |
|---|---|
| **T1** installer | install ×2 ⇒ 1 block, valid absolute paths, functional sourcing; uninstall ⇒ zshrc byte-identical; uninstall ×2 ⇒ exit 0; `--print` without side effects; `status` |
| **T2** zsh | non-interactive sourcing + double-source no-op; `_pi-shell-json-escape` (valid JSON via node, controls stripped); `_pi-shell-redact` (every v1 pattern masked, no gross false positive on `ls -la`, user regex + invalid regex); `_pi-shell-record` (on/off, ts/cwd/exit/cmd fields, multiline, quoting, retention purge, 700/600 permissions); `@pi --session-id` stable + warning-free under pty, warning fallback without tty; full dispatcher |
| **T3** `@pi` binary | stub `pi` journals argv+env: `--session-id <id> … -p -- "<prompt>"` contract, contract env, neutralized stdin, `-n`/`--name` sanitized, `-m`/`PI_SHELL_MODEL` (flag, env, precedence, validation), `--fresh` ⇒ `--no-session`, `--` and prompt starting with `-`, `@file` verbatim, `PI_SHELL_CONTEXT=1`, exit-code propagation, errors (pi missing, `-n` without value, no prompt) |
| **T4** extension | `pi -e extensions/pi-shell --help` contains `--pi-shell-context` (clean load); `test/fixtures/probe.ts` probe on a JSONL fixture (17 checks: parse, cwd filter, limit, tolerated corruption, anti-traversal guard) + API probe (10 checks); **model smoke**: `pi -e … -p --no-session` + **deterministic injection test** (`--pi-shell-context` + fixture → `pi-shell/context` message verified in the sandboxed session file via `--session-dir`) — both **SKIP cleanly** if `pi auth check` is not `ready` (gate `--model <defaultModel>`, overridable via `PI_SHELL_SMOKE_MODEL` / `PI_SHELL_SKIP_MODEL_SMOKE=1`) |
| **T4b** adversarial | quoting and empty arguments, JSONL newlines, umask 077/022 permissions, session-id traversal, tty/boot simulators, sed injection, corrupted/multiple installers, ZDOTDIR, paths with spaces |
| **T5** | manual E2E checklist below |

The `zsh -f` harness triggers neither precmd nor preexec nor zle: T2 therefore
tests the functions directly (the hooks are only thin wrappers).

### T5 — manual E2E checklist

1. `./bin/pi-shell-install install && exec zsh` — the prompt displays, `@pi` resolves.
2. `@pi "reply OK only"` — model answer; the session is persisted and reopenable with `pi --session <id>` from the same cwd.
3. `pi-shell status` — id = `<tty>-<pid>-<boot8>`; `pi-shell history on` (warning); type `ls -la` then `export TOKEN=…`; `pi-shell context` — commands appear, `TOKEN=…` redacted.
4. `pi --pi-shell-context -p "which commands did I run recently?"` (extension installed) — the shell context is in the session.
5. `/term-setup` in the pi TUI — instructions displayed (widget); `pi -e extensions/pi-shell -p "/term-setup"` — instructions on stderr, clean stdout.
6. `cd /tmp && @pi "ok"` — new pi session, same shell history; `pi-shell context --all` shows them.
7. `pi-shell forget --all && ./bin/pi-shell-install uninstall` — starting state restored.

## Development

- Never modify `~/.zshrc`, `~/.pi`, `~/.pi/agent/settings.json` during dev: all
  tests sandbox HOME/ZDOTDIR/`PI_SHELL_STATE_DIR`.
- The extension **never** writes to stdout in print mode (stdout belongs to pi);
  `pi.getFlag()` is only read in `session_start`.
- Pi invocations: always `--` before the prompt and `</dev/null`.

## License

[MIT](LICENSE)