/**
 * Test probe for extensions/pi-shell/state.ts.
 *
 * Loaded via `pi -e test/fixtures/probe.ts --help`: the factory (and this
 * top-level code) runs during extension load — no model call, no session.
 * Results are written to $PI_SHELL_PROBE_OUT (stdout is reserved for pi in
 * print mode, so nothing is ever written there; results are also mirrored to
 * stderr for humans).
 *
 * The test runner (test/test-extension.sh) prepares a fixture state dir and
 * env: PI_SHELL_STATE_DIR, PI_SHELL_SESSION_ID=probe-session,
 * PI_SHELL_INTEGRATION=1, PI_SHELL_PROBE_OUT.
 */

import { writeFileSync } from "node:fs";
import {
	integrated,
	readHistory,
	renderHistory,
	sessionId,
	stateDir,
} from "../../extensions/pi-shell/state.ts";

const results: string[] = [];
function check(name: string, ok: boolean, detail = ""): void {
	results.push(`${ok ? "PASS" : "FAIL"} ${name}${detail ? ` (${detail})` : ""}`);
}

try {
	// --- env-driven basics ---
	check("stateDir reads env", stateDir() === process.env.PI_SHELL_STATE_DIR, stateDir());
	check("sessionId reads env", sessionId() === process.env.PI_SHELL_SESSION_ID, String(sessionId()));
	check("integrated true with env", integrated() === true);

	// --- readHistory against the fixture JSONL (3 valid + 1 corrupt line) ---
	const sid = sessionId();
	const all = readHistory(sid, 100);
	check("readHistory parses valid lines, skips corrupt", all.length === 3, `got ${all.length}`);
	check("readHistory order oldest-first", all[0]?.cmd === "first" && all[2]?.cmd === "third");

	const filtered = readHistory(sid, 100, "/fixture/cwd");
	check(
		"readHistory cwd filter",
		filtered.length === 2 && filtered.every((e) => e.cwd === "/fixture/cwd"),
		`got ${filtered.length}`,
	);

	const limited = readHistory(sid, 2);
	check(
		"readHistory limit keeps the LAST entries",
		limited.length === 2 && limited[1]?.cmd === "third",
		`got ${limited.length}`,
	);

	check("readHistory unknown session -> []", readHistory("no-such-session-xyz", 10).length === 0);
	check("readHistory limit<=0 -> []", readHistory(sid, 0).length === 0);
	check("readHistory undefined sid -> []", readHistory(undefined, 10).length === 0);

	// --- renderHistory ---
	const rendered = renderHistory(all);
	check("renderHistory contains commands", rendered.includes("first") && rendered.includes("third"));
	check("renderHistory has header", rendered.startsWith("Recent shell commands"));
	check("renderHistory empty", renderHistory([]).includes("no recent"));

	// --- hostile PI_SHELL_SESSION_ID must be rejected (path traversal) ---
	const savedId = process.env.PI_SHELL_SESSION_ID;
	process.env.PI_SHELL_SESSION_ID = "../evil/../session";
	check("sessionId rejects traversal", sessionId() === undefined);
	process.env.PI_SHELL_SESSION_ID = "with/slash";
	check("sessionId rejects slash", sessionId() === undefined);
	process.env.PI_SHELL_SESSION_ID = savedId;
	// The fixture creates $SANDBOX/outside.jsonl; this must never be read.
	check("readHistory rejects traversal", readHistory("../../outside", 10).length === 0);

	// --- not integrated without env ---
	const savedIntegration = process.env.PI_SHELL_INTEGRATION;
	delete process.env.PI_SHELL_INTEGRATION;
	delete process.env.PI_SHELL_SESSION_ID;
	check("integrated false without env", integrated() === false);
	process.env.PI_SHELL_INTEGRATION = savedIntegration;
	process.env.PI_SHELL_SESSION_ID = savedId;
} catch (err) {
	results.push(`FAIL exception (${err instanceof Error ? err.stack ?? err.message : String(err)})`);
}

const text = `${results.join("\n")}\n`;
const out = process.env.PI_SHELL_PROBE_OUT;
if (out) {
	try {
		writeFileSync(out, text, "utf8");
	} catch {
		// fall through to stderr below
	}
}
process.stderr.write(text);