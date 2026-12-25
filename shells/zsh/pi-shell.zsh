# pi-shell.zsh — terminal integration for pi (zsh >= 5).
#
# Source this file (bin/pi-shell-install adds it to your .zshrc):
#
#   source /path/to/pi-shell/shells/zsh/pi-shell.zsh
#
# What you get:
#   @pi "question"              ask pi from the shell (session per terminal)
#   pi-shell ask ...            same, via the dispatcher (pure passthrough)
#   pi-shell history on|off     opt-in, redacted command history (default OFF)
#   pi-shell context [n] [--all]  recent redacted commands of this session
#   pi-shell status|forget|help
#
# Design notes (see README.md):
#   - History capture is opt-in and redacted with a sed -E heuristic that is
#     NOT exhaustive. pi session files are not redacted anyway.
#   - The precmd hook is prepended manually (`local rc=$?` first instruction);
#     add-zsh-hook is never used for precmd.
#   - JSON escaping and redaction happen in pure zsh/sed — no node/jq in hooks.

# Double-source guard.
[[ -n ${PI_SHELL_LOADED:-} ]] && return 0

if (( ${ZSH_VERSION%%.*} < 5 )); then
	print -u2 "pi-shell: requires zsh >= 5 (found $ZSH_VERSION)"
	return 1
fi
PI_SHELL_LOADED=1

# Tell @pi which shell we are: $$ is stable across zsh subshells (unlike
# getppid() observed by the @pi process when called through $()), so every
# invocation — direct or via command substitution — derives the same
# per-shell session id.
export PI_SHELL_SHELL_PID=$$

# ------------------------------------------------------------------- config --

# Repo home: PI_SHELL_HOME override, else deduced from this file's location
# (<repo>/shells/zsh/pi-shell.zsh -> three levels up).
if [[ -z ${PI_SHELL_HOME:-} ]]; then
	PI_SHELL_HOME=${0:A:h:h:h}
fi

# History capture is opt-in; retention default 2000 entries per session.
: "${PI_SHELL_HISTORY_ENABLED:=0}"
: "${PI_SHELL_HISTORY_MAX_ENTRIES:=2000}"

_pi-shell-default-state-dir() {
	print -r -- "${PI_SHELL_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pi-shell}"
}

# Resolve (and best-effort create, umask 077) the state dir; prints the path.
# Silent on mkdir failure — callers (_pi-shell-record) warn once and disable
# via _pi-shell-record-broken, so the precmd hook never spams.
_pi-shell-state-dir() {
	local dir
	dir=$(_pi-shell-default-state-dir)
	if [[ ! -d $dir ]]; then
		( umask 077; mkdir -p "$dir/history" "$dir/sessions" ) 2>/dev/null || true
	else
		chmod 700 "$dir" 2>/dev/null
		chmod 700 "$dir/history" "$dir/sessions" 2>/dev/null
	fi
	print -r -- "$dir"
}

# Locate the @pi binary: PATH first, else the repo's bin/. Cached.
_pi-shell-bin() {
	if [[ -n ${PI_SHELL__BIN:-} ]]; then
		print -r -- "$PI_SHELL__BIN"
		return 0
	fi
	local b=${commands[@pi]:-}
	[[ -n $b ]] || b=$PI_SHELL_HOME/bin/@pi
	if [[ ! -x $b ]]; then
		print -u2 "pi-shell: error: @pi binary not found (searched PATH and $PI_SHELL_HOME/bin)"
		return 1
	fi
	PI_SHELL__BIN=$b
	print -r -- "$b"
}

# Session id: ask @pi once, cache in PI_SHELL_SESSION_ID (per shell).
_pi-shell-session-id() {
	if [[ -n ${PI_SHELL_SESSION_ID:-} ]]; then
		print -r -- "$PI_SHELL_SESSION_ID"
		return 0
	fi
	local bin id
	if ! bin=$(_pi-shell-bin); then
		return 1
	fi
	id=$("$bin" --session-id) || id=""
	if [[ -z $id ]]; then
		print -u2 "pi-shell: warning: could not compute a session id via @pi"
		id="pi-$$"
	fi
	export PI_SHELL_SESSION_ID=$id
	print -r -- "$id"
}

# Capture the session id via a DIRECT fork (temp file + $(<file)) so the cache
# lands in the CALLING shell — a $() subshell would lose the export. Used by
# _pi-shell-record (called from the precmd hook, i.e. the main shell) and by
# the interactive eager init.
_pi-shell-cache-session-id() {
	[[ -n ${PI_SHELL_SESSION_ID:-} ]] && return 0
	local bin tmp id
	bin=${commands[@pi]:-}
	[[ -n $bin ]] || bin=$PI_SHELL_HOME/bin/@pi
	if [[ ! -x $bin ]]; then
		print -u2 "pi-shell: error: @pi binary not found (searched PATH and $PI_SHELL_HOME/bin)"
		return 1
	fi
	tmp=$(mktemp "${TMPDIR:-/tmp}/pi-shell-sid.XXXXXX") || return 1
	if ! "$bin" --session-id >"$tmp" 2>/dev/null; then
		rm -f "$tmp"
		return 1
	fi
	id=$(<"$tmp")
	rm -f "$tmp"
	[[ -n $id ]] || return 1
	export PI_SHELL_SESSION_ID=$id
	return 0
}

# ----------------------------------------------------------------- redaction --

# Built-in redaction rules (sed -E, '#' delimiter — no rule contains '#').
# HEURISTIC, NOT EXHAUSTIVE (see README "sécurité"). The command itself is
# only ever fed via stdin — never interpolated into a shell string.
_pi-shell-redact-rules() {
	cat <<'EOF'
s#(^|[^A-Za-z0-9_])sk-[A-Za-z0-9_-]{8,}#\1[redacted]#g
s#ghp_[A-Za-z0-9_-]{8,}#[redacted]#g
s#github_pat_[A-Za-z0-9_-]{8,}#[redacted]#g
s#glpat-[A-Za-z0-9_-]{8,}#[redacted]#g
s#(AKIA|ASIA)[A-Z0-9]{16}#[redacted]#g
s#xox[baprs]-[A-Za-z0-9-]{8,}#[redacted]#g
s#hf_[A-Za-z0-9]{8,}#[redacted]#g
s#npm_[A-Za-z0-9]{8,}#[redacted]#g
s#AIza[A-Za-z0-9_-]{8,}#[redacted]#g
s#-----BEGIN[^-]*PRIVATE KEY-----#[redacted]#g
s#-----END[^-]*PRIVATE KEY-----#[redacted]#g
s#://[^/:@[:space:]]*:[^/@[:space:]]*@#://[redacted]@#g
s#[Aa]uthorization:[[:space:]]*[Bb]earer[[:space:]]*[^[:space:]]*#Authorization: Bearer [redacted]#g
s#(^|[^A-Za-z0-9])(password|token|secret|api[_-]?key|passwd|pwd)([=[:space:]])[^[:space:]]*#\1\2\3[redacted]#g
s#(^|[^A-Za-z0-9])-p[^[:space:]-][^[:space:]]*#\1-p[redacted]#g
s#sshpass([[:space:]])-p([[:space:]]*)[^[:space:]]*#sshpass\1-p\2[redacted]#g
EOF
}

# Reads stdin, writes redacted stdout. Fails CLOSED (exit 1) if sed breaks,
# so a broken rule never leaks an unredacted command into history.
_pi-shell-redact() {
	local rules_file
	rules_file=$(mktemp "${TMPDIR:-/tmp}/pi-shell-rules.XXXXXX") || return 1
	_pi-shell-redact-rules >"$rules_file"

	if [[ -n ${PI_SHELL_REDACT_REGEX:-} ]]; then
		# User-added ERE rule ('/' delimiter; document: no '/' inside).
		if printf 'x' | sed -E "s/${PI_SHELL_REDACT_REGEX}/[redacted]/g" >/dev/null 2>&1; then
			print -r -- "s/${PI_SHELL_REDACT_REGEX}/[redacted]/g" >>"$rules_file"
		else
			print -u2 "pi-shell: warning: invalid PI_SHELL_REDACT_REGEX (ignored)"
		fi
	fi

	# Compile-check the whole rule set; drop the user rule if it breaks it.
	if ! sed -E -f "$rules_file" </dev/null >/dev/null 2>&1; then
		_pi-shell-redact-rules >"$rules_file"
		print -u2 "pi-shell: warning: redaction rules failed to compile; using built-ins only"
		if ! sed -E -f "$rules_file" </dev/null >/dev/null 2>&1; then
			rm -f "$rules_file"
			return 1
		fi
	fi

	local result
	if result=$(sed -E -f "$rules_file" 2>/dev/null); then
		rm -f "$rules_file"
		print -r -- "$result"
		return 0
	fi
	rm -f "$rules_file"
	return 1
}

# ------------------------------------------------------------------ json esc --

# Manual JSON string escaping (no node/jq in hooks): escapes \ " \n \t \r and
# strips other control chars < 0x20. Prints the escaped *content* (no quotes).
_pi-shell-json-escape() {
	local s=$1 i ch out=""
	local ctrl
	ctrl=$(printf '%b' '\001\002\003\004\005\006\007\010\013\014\016\017\020\021\022\023\024\025\026\027\030\031\032\033\034\035\036\037')
	local bs=$'\\'
	for (( i = 1; i <= ${#s}; i++ )); do
		ch=${s[i]}
		if [[ $ch == "$bs" ]]; then
			out+='\\'
		elif [[ $ch == '"' ]]; then
			out+='\"'
		elif [[ $ch == $'\n' ]]; then
			out+='\n'
		elif [[ $ch == $'\t' ]]; then
			out+='\t'
		elif [[ $ch == $'\r' ]]; then
			out+='\r'
		elif [[ $ctrl == *"$ch"* ]]; then
			continue
		else
			out+=$ch
		fi
	done
	print -r -- "$out"
}

# Inverse of _pi-shell-json-escape, for display only.
_pi-shell-json-unescape() {
	local s=$1 out="" i ch next
	local bs=$'\\'
	for (( i = 1; i <= ${#s}; i++ )); do
		ch=${s[i]}
		if [[ $ch == "$bs" ]] && (( i < ${#s} )); then
			next=${s[i + 1]}
			case $next in
			n) out+=$'\n' ;;
			t) out+=$'\t' ;;
			r) out+=$'\r' ;;
			*) out+=$next ;;
			esac
			(( i++ ))
		else
			out+=$ch
		fi
	done
	print -r -- "$out"
}

# ------------------------------------------------------------------- record --

# Mark history recording as broken for this shell: warn ONCE and disable, so
# the precmd hook never spams on every prompt. `pi-shell history on` resets.
_pi-shell-record-broken() {
	if [[ -z ${PI_SHELL__RECORD_BROKEN:-} ]]; then
		PI_SHELL__RECORD_BROKEN=1
		export PI_SHELL__RECORD_BROKEN
		print -u2 "pi-shell: warning: history recording disabled for this shell ($1)."
		print -u2 "pi-shell:        re-enable with: pi-shell history on"
	fi
	PI_SHELL_HISTORY_ENABLED=0
	export PI_SHELL_HISTORY_ENABLED
}

# Append one JSONL history entry + retention purge. Usage:
#   _pi-shell-write-history <file> <ts> <esc_cwd> <rc> <esc_cmd>
# Keeps at most PI_SHELL_HISTORY_MAX_ENTRIES (default 2000) via tail -n.
# Returns 0 on success, 1 if the append failed.
_pi-shell-write-history() {
	local file=$1 ts=$2 esc_cwd=$3 rc=$4 esc_cmd=$5
	local tmp max n

	printf '{"ts":"%s","cwd":"%s","exit":%s,"cmd":"%s"}\n' \
		"$ts" "$esc_cwd" "$rc" "$esc_cmd" >>"$file" || return 1
	chmod 600 "$file" 2>/dev/null

	# Retention purge: keep at most PI_SHELL_HISTORY_MAX_ENTRIES (default 2000).
	max=${PI_SHELL_HISTORY_MAX_ENTRIES:-2000}
	n=$(wc -l <"$file" 2>/dev/null)
	n=${n//[^0-9]/}
	if [[ -n $n ]] && (( n > max )); then
		tmp="$file.tmp.$$"
		if tail -n "$max" "$file" >"$tmp" 2>/dev/null; then
			chmod 600 "$tmp" 2>/dev/null
			mv "$tmp" "$file"
		else
			rm -f "$tmp"
		fi
	fi
	return 0
}

# Append one history entry. Usage: _pi-shell-record <exit-code> <command>
# No-op unless PI_SHELL_HISTORY_ENABLED=1. Pure-ish: no prompts, no pi calls.
# On a persistent failure (unwritable state dir, no session id) it disables
# recording for this shell and warns ONCE, so the precmd hook never spams.
_pi-shell-record() {
	local rc=${1:-0} cmd=${2:-}
	[[ ${PI_SHELL_HISTORY_ENABLED:-0} == 1 ]] || return 0
	[[ -n ${PI_SHELL__RECORD_BROKEN:-} ]] && return 0
	[[ -n $cmd ]] || return 0
	case $rc in
	(*[!0-9]* | '') rc=0 ;;
	esac

	local dir sid esc_cmd esc_cwd ts file tmp
	if ! dir=$(_pi-shell-state-dir); then
		_pi-shell-record-broken "cannot create state dir"
		return 1
	fi
	# Resolve (and cache in THIS shell) the session id.
	if [[ -z ${PI_SHELL_SESSION_ID:-} ]]; then
		_pi-shell-cache-session-id || true
	fi
	sid=${PI_SHELL_SESSION_ID:-}
	if [[ -z $sid ]]; then
		_pi-shell-record-broken "no session id"
		return 1
	fi

	local redacted
	if ! redacted=$(printf '%s' "$cmd" | _pi-shell-redact); then
		print -u2 "pi-shell: warning: redaction failed; command not recorded"
		return 1
	fi
	if ! esc_cmd=$(_pi-shell-json-escape "$redacted"); then
		print -u2 "pi-shell: warning: redaction failed; command not recorded"
		return 1
	fi

	ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	esc_cwd=$(_pi-shell-json-escape "$PWD")
	file="$dir/history/$sid.jsonl"

	if ! _pi-shell-write-history "$file" "$ts" "$esc_cwd" "$rc" "$esc_cmd"; then
		_pi-shell-record-broken "cannot write $file"
		return 1
	fi

	# Session metadata, atomic tmp+mv.
	local sfile="$dir/sessions/$sid.json"
	tmp="$sfile.tmp.$$"
	local esc_sid esc_name esc_tty tty_now
	esc_sid=$(_pi-shell-json-escape "$sid")
	esc_name=$(_pi-shell-json-escape "${PI_SHELL_SESSION_NAME:-}")
	tty_now=${PI_SHELL_TTY:-}
	[[ -n $tty_now ]] || tty_now=$(tty 2>/dev/null)
	case $tty_now in
	/dev/*) ;;
	*) tty_now="" ;;
	esac
	esc_tty=$(_pi-shell-json-escape "$tty_now")
	if ! printf '{"id":"%s","name":"%s","tty":"%s","cwd":"%s","updated":"%s"}\n' \
		"$esc_sid" "$esc_name" "$esc_tty" "$esc_cwd" "$ts" >"$tmp"; then
		rm -f "$tmp"
		return 1
	fi
	chmod 600 "$tmp" 2>/dev/null
	mv "$tmp" "$sfile" || { rm -f "$tmp"; return 1; }
	return 0
}

# -------------------------------------------------------------------- hooks --

_pi-shell-preexec() {
	local cmd=${1:-}
	[[ -n $cmd ]] || cmd=${2:-}
	PI_SHELL__PENDING_CMD=$cmd
}

_pi-shell-precmd() {
	local rc=$?
	local cmd=${PI_SHELL__PENDING_CMD:-}
	PI_SHELL__PENDING_CMD=""
	if [[ ${PI_SHELL_HISTORY_ENABLED:-0} == 1 ]]; then
		_pi-shell-record "$rc" "$cmd"
	fi
	return "$rc"
}

# Register hooks ONLY in interactive shells (tests source in non-interactive).
if [[ -o interactive ]]; then
	# Establish the session-id cache once per shell (best-effort, silent; the
	# lazy path in _pi-shell-session-id remains the fallback).
	_pi-shell-cache-session-id 2>/dev/null || true

	autoload -Uz add-zsh-hook
	add-zsh-hook preexec _pi-shell-preexec
	# precmd: prepend manually, never via add-zsh-hook (per plan); idempotent.
	if (( ! ${precmd_functions[(I)_pi-shell-precmd]} )); then
		precmd_functions=(_pi-shell-precmd $precmd_functions)
	fi
fi

# ---------------------------------------------------------------- dispatcher --

_pi-shell-usage() {
	cat <<'EOF'
pi-shell — terminal integration for pi

Usage: pi-shell <subcommand>

  ask <prompt...>          Ask pi (delegates to @pi; supports -n NAME, --fresh)
  history on|off|status    Opt-in redacted command history (on shows a warning)
  context [n] [--all]      Last n redacted commands of this session (cwd-filtered)
  status                   Session id, tty, history state, counts, state dir
  forget [--all]           Delete this session's history (or the whole state dir)
  help                     This message

Session note: pi sessions are per working directory. After `cd`, @pi opens a
new pi session while the shell-history file stays the same. Use
`pi-shell context --all` to see commands recorded from other directories.
EOF
}

_pi-shell-context() {
	local n=10 all=0 arg
	for arg in "$@"; do
		case $arg in
		--all) all=1 ;;
		(*[!0-9]* | '')
			print -u2 "pi-shell: usage: pi-shell context [n] [--all]"
			return 2
			;;
		*) n=$arg ;;
		esac
	done

	local dir sid file
	dir=$(_pi-shell-state-dir 2>/dev/null) || return 1
	sid=$(_pi-shell-session-id 2>/dev/null) || return 1
	file="$dir/history/$sid.jsonl"
	if [[ ! -f $file ]]; then
		print -r -- "pi-shell: no history for this session (enable with: pi-shell history on)"
		return 0
	fi

	# Compare stored (escaped) cwd against the escaped current cwd: no
	# unescaping needed for the filter.
	local esc_pwd line
	esc_pwd=$(_pi-shell-json-escape "$PWD")
	local -a kept=()
	while IFS= read -r line; do
		[[ -n $line ]] || continue
		if [[ $line =~ '^[{]"ts":"([^"]*)","cwd":"([^"]*)","exit":([0-9]+),"cmd":"(.*)"[}]$' ]]; then
			if (( all == 1 )) || [[ ${match[2]} == "$esc_pwd" ]]; then
				kept+=("${match[1]}"$'\t'"${match[3]}"$'\t'"${match[4]}")
			fi
		fi
	done <"$file"

	local total=${#kept[@]} from=1 i
	# zsh arrays are 1-based: keep the last n entries.
	(( total > n )) && from=$(( total - n + 1 ))
	local shown=0 ts rc cmd
	# NOTE: declare locals once — re-running `local name` inside a loop would
	# echo stale values on zsh 5.9.
	for (( i = from; i <= total; i++ )); do
		IFS=$'\t' read -r ts rc cmd <<<"${kept[i]}"
		print -r -- "$ts  exit=$rc  $(_pi-shell-json-unescape "$cmd")"
		(( shown++ ))
	done
	if (( shown == 0 )); then
		if (( all )); then
			print -r -- "pi-shell: no commands recorded yet"
		else
			print -r -- "pi-shell: no commands recorded for cwd $PWD (use --all to include other directories)"
		fi
	fi
	return 0
}

_pi-shell-status() {
	local dir sid name hist count tty_now
	dir=$(_pi-shell-state-dir 2>/dev/null) || dir=$(_pi-shell-default-state-dir)
	sid=$(_pi-shell-session-id 2>/dev/null) || sid="(unavailable)"
	name=${PI_SHELL_SESSION_NAME:-(none)}
	if [[ ${PI_SHELL_HISTORY_ENABLED:-0} == 1 ]]; then hist="on"; else hist="off"; fi
	count=0
	if [[ -f "$dir/history/$sid.jsonl" ]]; then
		count=$(wc -l <"$dir/history/$sid.jsonl" 2>/dev/null)
		count=${count//[^0-9]/}
		[[ -n $count ]] || count=0
	fi
	tty_now=${PI_SHELL_TTY:-}
	[[ -n $tty_now ]] || tty_now=$(tty 2>/dev/null)
	case $tty_now in
	/dev/*) ;;
	*) tty_now="(none)" ;;
	esac
	print -r -- "pi-shell status"
	print -r -- "  session id : $sid"
	print -r -- "  tty        : $tty_now"
	print -r -- "  name       : $name"
	print -r -- "  cwd        : $PWD"
	print -r -- "  history    : $hist"
	print -r -- "  commands   : $count"
	print -r -- "  state dir  : $dir"
	return 0
}

_pi-shell-forget() {
	local all=0 arg
	for arg in "$@"; do
		case $arg in
		--all) all=1 ;;
		(*)
			print -u2 "pi-shell: usage: pi-shell forget [--all]"
			return 2
			;;
		esac
	done
	local dir
	dir=$(_pi-shell-default-state-dir)
	if (( all )); then
		# Safety guard: never rm -rf a shallow/relative path (hostile or
		# typo'd PI_SHELL_STATE_DIR). Require absolute depth >= 2.
		if [[ $dir != /*/* ]]; then
			print -u2 "pi-shell: refusing to delete shallow/relative path: $dir"
			return 1
		fi
		if [[ -d $dir ]]; then
			rm -rf -- "$dir" && print -r -- "pi-shell: removed $dir"
		else
			print -r -- "pi-shell: nothing to remove ($dir does not exist)"
		fi
		return 0
	fi
	local sid file sfile removed=0
	sid=$(_pi-shell-session-id 2>/dev/null) || {
		print -u2 "pi-shell: cannot determine session id"
		return 1
	}
	file="$dir/history/$sid.jsonl"
	sfile="$dir/sessions/$sid.json"
	[[ -f $file ]] && { rm -f -- "$file" && removed=1; }
	[[ -f $sfile ]] && { rm -f -- "$sfile" && removed=1; }
	if (( removed )); then
		print -r -- "pi-shell: forgot history for session $sid"
	else
		print -r -- "pi-shell: no history for session $sid"
	fi
	return 0
}

pi-shell() {
	local sub=${1:-help}
	(( $# )) && shift
	case $sub in
	ask)
		local bin
		bin=$(_pi-shell-bin) || return 1
		"$bin" "$@"
		;;
	history)
		case ${1:-status} in
		on)
			# Security warning BEFORE activation (per plan).
			print -u2 "pi-shell: SECURITY WARNING — shell command history will be recorded to"
			print -u2 "pi-shell:   $(_pi-shell-default-state-dir)/history/<session-id>.jsonl"
			print -u2 "pi-shell: Redaction is heuristic and NOT exhaustive; secrets may still leak."
			print -u2 "pi-shell: pi session files themselves are never redacted. Disable: pi-shell history off"
			PI_SHELL_HISTORY_ENABLED=1
			export PI_SHELL_HISTORY_ENABLED
			unset PI_SHELL__RECORD_BROKEN
			print -r -- "pi-shell: history recording enabled for this shell."
			;;
		off)
			PI_SHELL_HISTORY_ENABLED=0
			export PI_SHELL_HISTORY_ENABLED
			print -r -- "pi-shell: history recording disabled."
			;;
		status)
			if [[ ${PI_SHELL_HISTORY_ENABLED:-0} == 1 ]]; then
				print -r -- "pi-shell: history recording is ON"
			else
				print -r -- "pi-shell: history recording is OFF (opt-in: pi-shell history on)"
			fi
			;;
		*)
			print -u2 "pi-shell: unknown history subcommand: $1 (expected on|off|status)"
			return 2
			;;
		esac
		;;
	context)
		_pi-shell-context "$@"
		;;
	status)
		_pi-shell-status
		;;
	forget)
		_pi-shell-forget "$@"
		;;
	help | --help | -h)
		_pi-shell-usage
		;;
	*)
		print -u2 "pi-shell: unknown subcommand: $sub"
		_pi-shell-usage >&2
		return 2
		;;
	esac
}