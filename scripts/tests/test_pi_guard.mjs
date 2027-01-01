// The one bash command a pi researcher may run.  node scripts/tests/test_pi_guard.mjs
import fs from "node:fs"; import os from "node:os"; import path from "node:path";
const dir = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "pages-")), "logs/pages"); process.env.ORCHESTRA_PAGES_DIR = dir;
const { default: guard, researchCommand: ok } = await import("../../plugins/orchestrated-skills/worker/pi-guard.ts");
const yes = [`search "a b" --n 5`, `search "it's (new) & <b>; or | c"`, `search 'cost in $'`, `fetch-text https://a.example/x?y=1 --max 100`,
  `fetch-text "https://a.example/?a=1&b=2" --max 8000`, `fetch-text 'https://a.example/?a=1&b=$2' --find "x y"`, ` fetch-media https://a.example/v`];
const no = [`curl https://a.example`, `search "a" && id`, `search "a"; id`, `search "a" | sh`, `search "$(id)"`, 'search "`id`"', `search a > f`, `search a\nid`,
  `search "a\nid"`, `search 'a' & id`, `fetch-text https://a.example/?a=1&id`, `search "a" "&& id`, `search 'a' '; id`, `search "a\\" ; id #"`, `search a\\;id`,
  `searchx a`, `search <(id)`, `search $HOME`, `search a\rid`, `search 'a'"$(id)"`, `search "'$(id)'"`];
const bad = [...yes.filter((c) => !ok.test(c)).map((c) => "refused: " + c), ...no.filter((c) => ok.test(c)).map((c) => "let through: " + c)];
const t = Date.now(); ok.test("search " + `"a" 'b' c `.repeat(5000) + ";"); if (Date.now() - t > 500) bad.push("slow on a long command");
// Pages are saved; the list of them appears only after a summary, right behind it, and stays the same until the next.
const on = {}; guard({ on: (e, f) => { on[e] = f; } });
const result = (command, text, isError = false) => on.tool_result({ toolName: "bash", input: { command }, content: [{ type: "text", text }], isError });
const ctx = { cwd: path.dirname(path.dirname(dir)) }, u = { role: "user", content: "q", timestamp: 1 }, sum = { role: "compactionSummary", summary: "s", timestamp: 2 };
await result("fetch-text 'https://a.example/list'", "| 1 | Alhemo | concizumab |\n".repeat(80)); await result("search x", "short"); await result("search y", "e".repeat(5000), true);
if (fs.readdirSync(dir).join() !== "001.txt,index.txt") bad.push("pages saved: " + fs.readdirSync(dir));
if (await on.context({ messages: [u] }, ctx)) bad.push("list shown without a summary");
const one = await on.context({ messages: [sum, u] }, ctx); await result("fetch-text https://b.example", "b".repeat(5000)); const two = await on.context({ messages: [sum, u, u] }, ctx);
const said = one?.messages[1].content[0].text ?? "";
if (one?.messages.length !== 3 || one.messages[2] !== u || !said.includes("logs/pages/") || !said.includes("001.txt (3k) fetch-text 'https://a.example/list'")) bad.push("list after a summary: " + said);
if (two?.messages[1].content[0].text !== said) bad.push("the list changed without a new summary");
if (!(await on.context({ messages: [{ ...sum, summary: "t" }] }, ctx)).messages[1].content[0].text.includes("002.txt")) bad.push("the list isn't renewed");
fs.rmSync(path.dirname(path.dirname(dir)), { recursive: true });
// Thinking only at checkpoints: rounds 1, 4, 7…; the checkpoint question goes with those requests and is not kept.
delete process.env.ORCHESTRA_PAGES_DIR; process.env.ORCHESTRA_THINK_ROUNDS = "4 3";
const h = {}, levels = []; guard({ on: (e, f) => { h[e] = f; }, setThinkingLevel: (l) => levels.push(l) }); await h.agent_start();
const asked = []; for (let r = 1; r <= 8; r++) { if ((await h.context({ messages: [u] }))?.messages[1].content[0].text.startsWith(`Checkpoint after ${r - 1} rounds`)) asked.push(r); await h.turn_end(); }
if (asked.join() !== "4,7" || levels.join() !== "off,off,medium,off,off,medium,off,off") bad.push(`checkpoints at ${asked}, levels ${levels}`);
process.env.ORCHESTRA_THINK_ROUNDS = ""; const none = {}; guard({ on: (e, f) => { none[e] = f; } }); if (none.turn_end || none.context) bad.push("checkpoints without the setting");
// An app's chats share a workspace: only the run's folder and the chat's own files open; files only means no command at all.
const ws = fs.mkdtempSync(path.join(os.tmpdir(), "chats-")), run = path.join(ws, "runs/r1"), mine = path.join(ws, "up/c1"), his = path.join(ws, "up/c2");
for (const d of [run, mine, his]) fs.mkdirSync(d, { recursive: true });
fs.writeFileSync(path.join(his, "b.txt"), "x"); fs.symlinkSync(path.join(his, "b.txt"), path.join(run, "link"));
const g = {}; guard({ on: (e, f) => { g[e] = f; } });
const blocked = async (toolName, input) => !!(await g.tool_call({ toolName, input }, { cwd: run }))?.block;
const want = async (b, toolName, input) => { if (await blocked(toolName, input) !== b) bad.push(`${b ? "let through" : "refused"}: ${toolName} ${JSON.stringify(input)} files=${process.env.RA_CHAT_FILES} noweb=${process.env.RA_NO_WEB}`); };
await want(false, "read", { path: "../r2/report.md" }); // no app, no limit
for (const files of [mine, ""]) {
  process.env.RA_CHAT_FILES = files;
  for (const p of [his + "/b.txt", "../r2/x", "link", "~/x", "@../r2/x", "file:///etc/passwd", "..", mine + "2/x", mine + "/../c2/b.txt"]) await want(true, "read", { path: p });
  for (const p of ["logs/pages/001.txt", ".", run + "/brief.md"]) await want(false, "read", { path: p });
  await want(files === "", "read", { path: mine + "/a.txt" }); await want(true, "ls", { path: ws }); await want(false, "grep", { pattern: "x" });
  for (const c of ["fetch-text runs/r2/x", "fetch-text --max 5 'x'", "fetch-text https://a.example /x", "fetch-text --find https://a.example /x"]) await want(true, "bash", { command: c });
  for (const c of ["search x", "fetch-text 'https://a.example/?a=1' --max 5 --find \"a b\"", "fetch-text --browser https://a.example"]) await want(false, "bash", { command: c });
}
process.env.RA_NO_WEB = "1"; for (const c of ["search x", "fetch-text https://a.example", "fetch-media https://a.example"]) await want(true, "bash", { command: c });
fs.rmSync(ws, { recursive: true });
console.log(bad.length ? "FAIL " + bad.join("\nFAIL ") : `ok   ${yes.length} allowed, ${no.length} refused, pages listed after a summary, thinking at checkpoints, only the chat's files open`);
process.exit(bad.length ? 1 : 0);
