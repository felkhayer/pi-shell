/**
 * Exercises the extension through a mock ExtensionAPI during `pi -e ... --help`.
 * Results go to a sandbox file; the extension itself must not write stdout.
 */
import { writeFileSync } from "node:fs";
import factory from "../../extensions/pi-shell/index.ts";

const results: string[] = [];
function check(name: string, ok: boolean, detail = ""): void {
	results.push(`${ok ? "PASS" : "FAIL"} ${name}${detail ? ` (${detail})` : ""}`);
}

const flags: Record<string, unknown> = {};
const commands: Record<string, any> = {};
const tools: Record<string, any> = {};
const events: Record<string, any> = {};
const sent: any[] = [];
let flagValue = false;
const pi = {
	registerFlag(name: string, definition: unknown) { flags[name] = definition; },
	on(name: string, callback: unknown) { events[name] = callback; },
	registerCommand(name: string, definition: unknown) { commands[name] = definition; },
	registerTool(definition: any) { tools[definition.name] = definition; },
	getFlag(name: string) { return name === "pi-shell-context" ? flagValue : false; },
	sendMessage(message: unknown, options: unknown) { sent.push({ message, options }); },
};
factory(pi as any);

check("flag registered", "pi-shell-context" in flags);
check("shell_context tool registered", "shell_context" in tools);
check("term-setup command registered", "term-setup" in commands);

delete process.env.PI_SHELL_INTEGRATION;
delete process.env.PI_SHELL_SESSION_ID;
const noIntegration = await tools.shell_context.execute("call", { limit: 20, all: false });
check(
	"tool without integration is explanatory",
	noIntegration.details?.source === "not-integrated" && noIntegration.content?.[0]?.text.includes("No pi-shell"),
);

let stdoutWrites = 0;
let stderrText = "";
const originalStdout = process.stdout.write;
const originalStderr = process.stderr.write;
(process.stdout as any).write = (...args: any[]) => { stdoutWrites++; return true; };
(process.stderr as any).write = (chunk: any) => { stderrText += String(chunk); return true; };
await commands["term-setup"].handler({}, { hasUI: false });
(process.stdout as any).write = originalStdout;
(process.stderr as any).write = originalStderr;
check("term-setup print mode writes no stdout", stdoutWrites === 0, `writes=${stdoutWrites}`);
check("term-setup print mode uses stderr", stderrText.includes("pi-shell-install install"));

let widget: any;
let notified: any;
await commands["term-setup"].handler({}, {
	hasUI: true,
	ui: {
		setWidget(...args: any[]) { widget = args; },
		notify(...args: any[]) { notified = args; },
	},
});
check("term-setup TUI uses widget", Array.isArray(widget) && widget[0] === "pi-shell-setup" && Boolean(notified));

process.env.PI_SHELL_INTEGRATION = "1";
process.env.PI_SHELL_SESSION_ID = "api-probe-session";
const integratedResult = await tools.shell_context.execute("call", { limit: 20, all: false });
check(
	"tool reads integrated history",
	integratedResult.details?.count === 1 && integratedResult.content?.[0]?.text.includes("api-probe-canary"),
);

flagValue = true;
sent.length = 0;
await events.session_start({}, { mode: "print" });
check(
	"session_start injects with flag and integration",
	sent.length === 1 && sent[0].message.customType === "pi-shell/context" &&
		sent[0].message.content.includes("api-probe-canary") && sent[0].options.triggerTurn === false,
);
flagValue = false;
sent.length = 0;
await events.session_start({}, { mode: "print" });
check("session_start does not inject without flag", sent.length === 0);

const text = `${results.join("\n")}\n`;
const out = process.env.PI_SHELL_PROBE_OUT;
if (out) writeFileSync(out, text, "utf8");
process.stderr.write(text);
if (results.some((line) => line.startsWith("FAIL"))) process.exitCode = 1;
