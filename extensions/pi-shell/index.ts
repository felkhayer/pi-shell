/**
 * pi-shell extension — connects pi to the pi-shell terminal integration.
 *
 * - flag  --pi-shell-context : inject the last shell commands at session start
 * - tool  shell_context      : read the opt-in redacted shell history on demand
 * - cmd   /term-setup        : display setup instructions (never writes files)
 * - TUI  status bar          : pi-shell session indicator
 *
 * Print-mode discipline: stdout belongs to pi; diagnostics/instructions go to
 * stderr. pi.getFlag() is only read inside session_start, never in the factory.
 */

import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { integrated, readHistory, renderHistory, sessionId, stateDir } from "./state.ts";

const extDir = dirname(fileURLToPath(import.meta.url));
/** <repo>/extensions/pi-shell -> <repo> */
const repoRoot = dirname(dirname(extDir));

function setupInstructions(): string {
	return [
		"pi-shell — terminal setup",
		"",
		"1) Shell integration (adds a managed block to your zshrc — run it yourself):",
		`     ${repoRoot}/bin/pi-shell-install install && exec zsh`,
		"",
		"2) This extension (enables --pi-shell-context; optional):",
		`     pi install ${extDir}`,
		"",
		"Then, in your shell:",
		"     pi-shell history on     # opt-in, redacted command history",
		'     @pi "your question"     # ask pi from the terminal',
		"",
		"pi-shell never writes configuration files by itself; /term-setup only",
		"displays these instructions.",
	].join("\n");
}

export default function (pi: ExtensionAPI) {
	pi.registerFlag("pi-shell-context", {
		description: "Inject recent shell history (pi-shell integration) into the session at startup",
		type: "boolean",
		default: false,
	});

	pi.on("session_start", async (_event, ctx) => {
		// Status bar (TUI only; setStatus is a no-op without a UI anyway).
		if (ctx.mode === "tui") {
			const sid = sessionId();
			ctx.ui.setStatus("pi-shell", sid ? `pi-shell:${sid}` : "pi-shell");
		}

		// Context injection. pi.getFlag() is read HERE only — in the factory it
		// would still return the default.
		if (pi.getFlag("pi-shell-context") === true && integrated()) {
			const entries = readHistory(sessionId(), 20, process.cwd());
			if (entries.length > 0) {
				pi.sendMessage(
					{
						customType: "pi-shell/context",
						content: renderHistory(entries),
						display: true,
					},
					{ triggerTurn: false },
				);
			}
		}
	});

	pi.registerCommand("term-setup", {
		description: "Show pi-shell terminal setup instructions (never writes files)",
		handler: async (_args, ctx) => {
			const text = setupInstructions();
			if (ctx.hasUI) {
				// Persistent multi-line display above the editor (TUI and RPC).
				ctx.ui.setWidget("pi-shell-setup", text.split("\n"));
				ctx.ui.notify("pi-shell setup instructions shown above the editor", "info");
			} else {
				// Print/JSON mode: stdout is reserved for pi output.
				process.stderr.write(text + "\n");
			}
		},
	});

	pi.registerTool({
		name: "shell_context",
		label: "Shell context",
		description:
			"Read recent commands recorded by the pi-shell terminal integration (opt-in, redacted heuristic history).",
		promptGuidelines: [
			"Use shell_context when the user asks what commands they ran recently in their terminal, reports recent shell errors, or wants to continue work from their shell history.",
		],
		parameters: Type.Object({
			limit: Type.Optional(
				Type.Number({ description: "Maximum number of commands to return (default 20, max 500)." }),
			),
			all: Type.Optional(
				Type.Boolean({
					description: "Include commands recorded from other working directories (default false: current cwd only).",
				}),
			),
		}),
		async execute(_toolCallId, params) {
			const limit =
				typeof params.limit === "number" && params.limit > 0 ? Math.min(params.limit, 500) : 20;
			const all = params.all === true;
			const sid = sessionId();
			const source = join(stateDir(), "history", sid ? `${sid}.jsonl` : "(no-session)");

			if (!integrated()) {
				return {
					content: [
						{
							type: "text",
							text: "No pi-shell terminal integration detected for this session. shell_context reads the opt-in command history recorded by the zsh integration. To enable it: install the shell integration (pi-shell-install install), then run `pi-shell history on` in your terminal, and ask pi via @pi (or start pi with --pi-shell-context).",
						},
					],
					details: { count: 0, source: "not-integrated" },
				};
			}

			const entries = readHistory(sid, limit, all ? undefined : process.cwd());
			if (entries.length === 0) {
				const where = all ? "" : ` for cwd ${process.cwd()}`;
				return {
					content: [
						{
							type: "text",
							text: `pi-shell integration detected (session ${sid ?? "?"}) but no matching commands found${where}. History capture may be off (enable with: pi-shell history on), or entries may be filtered out by cwd (retry with all=true).`,
						},
					],
					details: { count: 0, source },
				};
			}

			return {
				content: [{ type: "text", text: renderHistory(entries) }],
				details: { count: entries.length, source },
			};
		},
	});
}
