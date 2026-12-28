/**
 * pi-guard: pi's version of the permissions in worker/agent/researcher.md (keep them in sync). pi has
 * no permission rules of its own; dispatch-research.sh loads this with -e. pi runs only as a
 * researcher (since 0.11.0 the development path uses opencode only).
 *
 * bash only as ONE plain `search`, `fetch-text` or `fetch-media` command (no pipes, chaining,
 * redirection or substitution); no writes at all; no .env reads (.env.example is fine).
 * A blocked call returns its reason to the model, which goes on.
 */
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Outside quotes no character that means something to the shell; inside single quotes anything, inside
// double quotes anything but $ ` \ (web addresses have & in them: 10 refused in one run, 2026-12-27).
export const researchCommand = /^[ \t]*(search|fetch-text|fetch-media)[ \t](?:[^;&|`$<>\n\r\\'"()]|'[^'\n\r]*'|"[^"`$\\\n\r]*")*$/;

function isEnvFile(p: string): boolean {
	const base = path.basename(p);
	return (base === ".env" || base.startsWith(".env.")) && base !== ".env.example";
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		const input = event.input as Record<string, unknown>;
		if (event.toolName === "bash") {
			if (researchCommand.test(String(input.command ?? ""))) return undefined;
			return { block: true, reason: "Researchers may run only one plain search, fetch-text or fetch-media command per call (no pipes, ;, && or redirects). Put a web address in single quotes." };
		}
		if (event.toolName === "write" || event.toolName === "edit") {
			return { block: true, reason: "Researchers don't write files: your final reply is the findings." };
		}
		const p = input.path ?? input.file_path;
		if (typeof p !== "string") return undefined;
		const rel = path.relative(ctx.cwd, path.resolve(ctx.cwd, p));
		if (isEnvFile(rel)) return { block: true, reason: `${p}: .env files are not readable` };
		return undefined;
	});
}
