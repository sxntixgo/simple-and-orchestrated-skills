/**
 * pi-guard: pi's version of the permissions in worker/agent/*.md (keep them in sync). pi has no
 * permission rules of its own; the dispatchers load this with -e and set ORCHESTRA_PI_ROLE.
 *
 * implementer (default): blocks git commands that commit or move branches, package installs,
 *   containers, remote shells and downloads, sudo, `rm -rf /`; reading .env files (.env.example is
 *   fine); writing outside the worktree or into .git/, .orchestra/, .worktrees/.
 * researcher: bash only as ONE plain `search`, `fetch-text` or `fetch-media` command (no pipes,
 *   chaining, redirection or substitution); no writes at all; no .env reads.
 * A blocked call returns its reason to the model, which goes on.
 */
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const role = process.env.ORCHESTRA_PI_ROLE === "researcher" ? "researcher" : "implementer";

const start = String.raw`(^|[\s;&|(\x60$])`; // start of a command: line start or a shell separator
const deniedCommands: RegExp[] = [
	new RegExp(start + String.raw`git(\s+-C\s+\S+)?\s+(commit|push|reset|checkout|switch|rebase|merge|worktree|branch|stash|clean)\b`),
	new RegExp(start + String.raw`(docker|ssh|scp|curl|wget|sudo)\b`),
	// installs: a missing tool is a `blocked` result, not something to install (devbench 2026-11-29:
	// pi tried `uv pip install pytest --offline` when pytest was missing)
	new RegExp(start + String.raw`(pip3?|pipx|apt|apt-get|brew)\s+install\b`),
	new RegExp(start + String.raw`(python3?\s+-m\s+pip|uv\s+pip)\s+install\b`),
	new RegExp(start + String.raw`uv\s+(add|tool\s+install|run\b[^\n]*--with)\b`),
	/\brm\s+-[a-zA-Z]*r[a-zA-Z]*f?[a-zA-Z]*\s+\/(\*|\s|$)/,
];
const researchCommand = /^\s*(search|fetch-text|fetch-media)\s[^;&|`$<>\n\\]*$/;
const protectedDirs = /(^|\/)\.(git|orchestra|worktrees)(\/|$)/;

function isEnvFile(p: string): boolean {
	const base = path.basename(p);
	return (base === ".env" || base.startsWith(".env.")) && base !== ".env.example";
}

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		const input = event.input as Record<string, unknown>;
		if (event.toolName === "bash") {
			const command = String(input.command ?? "");
			if (role === "researcher") {
				if (researchCommand.test(command)) return undefined;
				return { block: true, reason: "Researchers may run only one plain search, fetch-text or fetch-media command per call (no pipes, ;, && or redirects)." };
			}
			if (deniedCommands.some((r) => r.test(command))) {
				return {
					block: true,
					reason: "Not allowed for the implementer (no commits, branch changes, installs, network, containers or sudo). If the task needs it, report status: blocked in RESULT.md.",
				};
			}
			return undefined;
		}
		const p = input.path ?? input.file_path;
		if (event.toolName === "write" || event.toolName === "edit") {
			if (role === "researcher") return { block: true, reason: "Researchers don't write files: your final reply is the findings." };
		}
		if (typeof p !== "string") return undefined;
		const rel = path.relative(ctx.cwd, path.resolve(ctx.cwd, p));
		if (isEnvFile(rel)) return { block: true, reason: `${p}: .env files are not readable` };
		if (event.toolName === "write" || event.toolName === "edit") {
			if (rel.startsWith("..") || path.isAbsolute(rel) || protectedDirs.test(rel)) {
				return { block: true, reason: `${p}: write only inside the worktree, never .git/, .orchestra/ or .worktrees/` };
			}
		}
		return undefined;
	});
}
