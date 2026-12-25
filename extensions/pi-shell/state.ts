/**
 * pi-shell state helpers.
 *
 * Pure, tolerant readers over the state directory written by
 * shells/zsh/pi-shell.zsh (history JSONL + session metadata). No side
 * effects beyond reading; every failure mode degrades to empty results.
 */

import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export interface HistoryEntry {
	ts: string;
	cwd: string;
	exit: number;
	cmd: string;
}

/** Session ids accepted by pi: alnum at both ends, [A-Za-z0-9._-] inside. */
const SESSION_ID_RE = /^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$/;

/** State directory: PI_SHELL_STATE_DIR, else ${XDG_STATE_HOME|$HOME/.local/state}/pi-shell. */
export function stateDir(): string {
	const fromEnv = process.env.PI_SHELL_STATE_DIR;
	if (fromEnv) return fromEnv;
	const base = process.env.XDG_STATE_HOME || join(homedir(), ".local", "state");
	return join(base, "pi-shell");
}

/**
 * Current session id from the environment. Undefined when unset or malformed
 * (guards against path traversal via a hostile PI_SHELL_SESSION_ID).
 */
export function sessionId(): string | undefined {
	const id = process.env.PI_SHELL_SESSION_ID;
	if (!id) return undefined;
	if (!SESSION_ID_RE.test(id)) return undefined;
	return id;
}

/** True when the pi-shell terminal integration is active for this session. */
export function integrated(): boolean {
	if (process.env.PI_SHELL_INTEGRATION === "1") return true;
	return sessionId() !== undefined;
}

/**
 * Read the last `limit` history entries for a session, oldest first.
 * Corrupted lines are skipped; missing files yield [].
 * When cwdFilter is given, only entries recorded in that directory are kept.
 */
export function readHistory(
	sid: string | undefined,
	limit: number,
	cwdFilter?: string,
): HistoryEntry[] {
	if (!sid || !SESSION_ID_RE.test(sid) || limit <= 0) return [];
	const file = join(stateDir(), "history", `${sid}.jsonl`);
	let raw: string;
	try {
		if (!existsSync(file)) return [];
		raw = readFileSync(file, "utf8");
	} catch {
		return [];
	}
	const entries: HistoryEntry[] = [];
	for (const line of raw.split("\n")) {
		if (!line.trim()) continue;
		let obj: unknown;
		try {
			obj = JSON.parse(line);
		} catch {
			continue; // tolerate corrupted lines
		}
		if (!obj || typeof obj !== "object") continue;
		const e = obj as Record<string, unknown>;
		if (
			typeof e.ts !== "string" ||
			typeof e.cwd !== "string" ||
			typeof e.exit !== "number" ||
			typeof e.cmd !== "string"
		) {
			continue;
		}
		if (cwdFilter && e.cwd !== cwdFilter) continue;
		entries.push({ ts: e.ts, cwd: e.cwd, exit: e.exit, cmd: e.cmd });
	}
	return entries.slice(Math.max(0, entries.length - limit));
}

/** Render entries as a compact, LLM-friendly text block. */
export function renderHistory(entries: HistoryEntry[]): string {
	if (entries.length === 0) return "(no recent shell commands recorded)";
	const lines = entries.map((e) => `${e.ts}  [exit ${e.exit}]  ${e.cwd}  $ ${e.cmd}`);
	return [
		"Recent shell commands (redacted heuristically from this terminal's opt-in shell history):",
		...lines,
	].join("\n");
}