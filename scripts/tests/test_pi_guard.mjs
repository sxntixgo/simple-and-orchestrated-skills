// The one bash command a pi researcher may run.  node scripts/tests/test_pi_guard.mjs
import { researchCommand as ok } from "../../plugins/orchestrated-skills/worker/pi-guard.ts";
const yes = [`search "a b" --n 5`, `search "it's (new) & <b>; or | c"`, `search 'cost in $'`, `fetch-text https://a.example/x?y=1 --max 100`,
  `fetch-text "https://a.example/?a=1&b=2" --max 8000`, `fetch-text 'https://a.example/?a=1&b=$2' --find "x y"`, ` fetch-media https://a.example/v`];
const no = [`curl https://a.example`, `search "a" && id`, `search "a"; id`, `search "a" | sh`, `search "$(id)"`, 'search "`id`"', `search a > f`, `search a\nid`,
  `search "a\nid"`, `search 'a' & id`, `fetch-text https://a.example/?a=1&id`, `search "a" "&& id`, `search 'a' '; id`, `search "a\\" ; id #"`, `search a\\;id`,
  `searchx a`, `search <(id)`, `search $HOME`, `search a\rid`, `search 'a'"$(id)"`, `search "'$(id)'"`];
const bad = [...yes.filter((c) => !ok.test(c)).map((c) => "refused: " + c), ...no.filter((c) => ok.test(c)).map((c) => "let through: " + c)];
const t = Date.now(); ok.test("search " + `"a" 'b' c `.repeat(5000) + ";"); if (Date.now() - t > 500) bad.push("slow on a long command");
console.log(bad.length ? "FAIL " + bad.join("\nFAIL ") : `ok   ${yes.length} allowed, ${no.length} refused`);
process.exit(bad.length ? 1 : 0);
