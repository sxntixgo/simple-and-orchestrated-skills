/**
 * implementer-guard: pi's version of the permissions in opencode/agent/implementer.md (keep the two
 * in sync). pi has no permission rules of its own; dispatch.sh loads this with -e for every run.
 *
 * Blocks: git commands that commit or move branches, containers, remote shells and downloads, sudo,
 * `rm -rf /`; reading .env files (.env.example is fine); writing outside the worktree or into
 * .git/, .orchestra/, .worktrees/. A blocked call returns its reason to the model, which goes on.
 */
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const start = String.raw`(^|[\s;&|(\x60$])`; // start of a command: line start or a shell separator
const deniedCommands: RegExp[] = [
	new RegExp(start + String.raw`git(\s+-C\s+\S+)?\s+(commit|push|reset|checkout|switch|rebase|merge|worktree|branch|stash|clean)\b`),
	new RegExp(start + String.raw`(docker|ssh|scp|curl|wget|sudo)\b`),
	/\brm\s+-[a-zA-Z]*r[a-zA-Z]*f?[a-zA-Z]*\s+\/(\*|\s|$)/,
];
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
			if (deniedCommands.some((r) => r.test(command))) {
				return {
					block: true,
					reason: "Not allowed for the implementer (no commits, branch changes, network, containers or sudo). If the task needs it, report status: blocked in RESULT.md.",
				};
			}
			return undefined;
		}
		const p = input.path ?? input.file_path;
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
