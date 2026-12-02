#!/usr/bin/env python3
"""e2e — live end-to-end runs of the simple skills vs the orchestrated ones (real tools, real
local model, nothing dry). Runs from the host; each run happens inside a devcontainer.

  e2e.py run    --out <dir> [--only d1-durations:A,r2-http-idempotency:simple] [--parallel-simple 2]
  e2e.py grade  --out <dir>        # blind Claude judge for the research reports
  e2e.py report --out <dir>        # Markdown tables

Pipelines
  development (cases/d*/: repo/, SPEC.md, hidden/ tests the runs never see):
    A   writing-plans → software-development          (Claude only)
    D   software-development, no plan document          (Claude only)
    OC  claude-orchestrate-development on the spec, implementer opencode (before 0.10: writing-plans first)
    PI  the same, implementer pi
  research (cases/research.json):
    simple  online-research                             (Claude only)
    OC / PI claude-orchestrate-research with opencode / pi researchers

Measured per run: wall time (all sessions; the orchestrator's one-session-per-phase stops are
resumed like a user would, up to --max-sessions), Claude tokens and cost from `claude -p
--output-format json` (`modelUsage`: every model, subagents included), local-model tokens from the
model server's llama.cpp slot timings in the run's time window (orchestrated runs go one at a
time so the window is theirs; see --server-log), and checks passed: the hidden tests per test
method plus mechanical checks (development), or the judge's assertions (research).
"""
import argparse, concurrent.futures as cf, json, re, shlex, subprocess, sys, time
from datetime import datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent
# Environment (defaults fit the author's setup): the model server's ssh host, the devcontainers'
# name prefixes and the research workspace path inside its container.
import os
MODEL_HOST = os.environ.get("E2E_MODEL_HOST", "atlas")
DEV_CTR = os.environ.get("E2E_DEV_CONTAINER", "homestack-")
RESEARCH_CTR = os.environ.get("E2E_RESEARCH_CONTAINER", "research-research")
RESEARCH_WS = os.environ.get("E2E_RESEARCH_WS", "/workspaces/research")
CASES = HERE / "cases"
sys.path.insert(0, str(HERE.parent))
import abeval  # noqa: E402  (judge prompt and claude() helper)

DEV_PIPES = ("A", "D", "OC", "PI")
RES_PIPES = ("simple", "OC", "PI")
TOOLS = "Bash,Edit,Write,Read,Glob,Grep,Skill,Agent,TodoWrite,WebSearch,WebFetch"
STD = ("Work autonomously: don't ask questions, decide and state your assumptions. "
       "Don't push anything.")
PROMPTS = {
    "A": "Implement SPEC.md in this repository. First use the simple-skills:writing-plans skill to write "
         "the plan to docs/plans/. Then implement the plan with the simple-skills:software-development skill. "
         "Commit to main when the tests pass. " + STD,
    "D": "Implement SPEC.md in this repository with the simple-skills:software-development skill (no separate "
         "plan document). Commit to main when the tests pass. " + STD,
    "OC": "Implement SPEC.md in this repository with the orchestrated-skills:claude-orchestrate-development "
          "skill (.orchestra/config.json already sets the implementer). " + STD,
    "simple": "Use the simple-skills:online-research skill to answer this question, then write the final "
              "answer with its sources to {report}.\n\nQuestion: {q}\n\n" + STD,
    "ORES": "Use the orchestrated-skills:claude-orchestrate-research skill on this question. Use the run name "
            "`{run}` (runs/{run}/). Skip the publish step: leave report.md in the run folder only.\n\n"
            "Question: {q}\n\n" + STD,
}
PROMPTS["PI"] = PROMPTS["OC"]
RESUME = "Resume run `{run}` with the orchestrated-skills:claude-orchestrate-development skill. " + STD


def sh(cmd, inp=None, timeout=None):
    return subprocess.run(cmd, input=inp, capture_output=True, text=True, timeout=timeout)


def container(prefix):
    names = sh(["docker", "ps", "--format", "{{.Names}}"]).stdout.split()
    m = [n for n in names if n.startswith(prefix)]
    if not m:
        sys.exit(f"no running container {prefix}*")
    return m[0]


def dx(ctr, cmd, inp=None, timeout=600):
    return sh(["docker", "exec", "-i", "-u", "vscode", ctr, "bash", "-lc", cmd], inp, timeout)


def atlas_now():
    return sh(["ssh", MODEL_HOST, "date '+%Y-%m-%d %H:%M:%S'"]).stdout.strip()


# ---------- Claude sessions
def claude_session(ctr, cwd, prompt, timeout_min):
    t0 = time.time()
    cmd = (f"cd {shlex.quote(cwd)} && claude -p --output-format json --permission-mode acceptEdits "
           f"--allowedTools {shlex.quote(TOOLS)}")
    try:
        p = dx(ctr, cmd, prompt, timeout=timeout_min * 60)
        raw = p.stdout
    except subprocess.TimeoutExpired:
        return {"error": "timeout", "wall_s": round(time.time() - t0)}
    try:
        j = json.loads(raw)
    except ValueError:
        return {"error": (p.stderr or raw)[-1500:], "wall_s": round(time.time() - t0)}
    return {"result": j.get("result", ""), "is_error": j.get("is_error", False), "turns": j.get("num_turns"),
            "cost_usd": j.get("total_cost_usd") or 0.0, "model_usage": j.get("modelUsage") or {},
            "wall_s": round(time.time() - t0)}


def wait_for_reset(ctr, msg):
    """Usage limit hit: poll every 10 min with a one-word session until Claude answers again.
    (Parsing the reset time from the message proved unreliable: time zones, already-passed resets.)"""
    print("usage limit: polling every 10 min", flush=True)
    while True:
        time.sleep(600)
        p = claude_session(ctr, "/tmp", "Reply with just: ok", 5)
        if not limited(p) and not p.get("error"):
            return


def limited(s):
    return bool(abeval.LIMIT_RE.search((s.get("result") or s.get("error") or "")[:400]))


def add_usage(total, mu):
    for model, u in mu.items():
        t = total.setdefault(model, {})
        for k, v in u.items():
            if isinstance(v, (int, float)):
                t[k] = t.get(k, 0) + v


# ---------- local-model tokens from the llama.cpp slot timings (LM Studio server log)
TS = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]")
PE = re.compile(r"slot print_timing: id\s+\d+ \| task (\d+) \| prompt eval time =\s+[\d.]+ ms /\s+(\d+) tokens")
EV = re.compile(r"slot print_timing: id\s+\d+ \| task (\d+) \|\s+eval time =\s+[\d.]+ ms /\s+(\d+) tokens")
STOP = re.compile(r"stop processing: n_tokens = (\d+)")


def local_tokens(t0, t1, log_glob, waits=()):
    a, b = (datetime.strptime(x, "%Y-%m-%d %H:%M:%S") for x in (t0, t1))
    skip = [tuple(datetime.strptime(x, "%Y-%m-%d %H:%M:%S") for x in w) for w in waits]
    text = sh(["ssh", MODEL_HOST, f"cat {log_glob}"]).stdout
    last, pend, out = None, {}, {"requests": 0, "prompt_processed": 0, "generated": 0, "context_total": 0}
    for line in text.splitlines():
        m = TS.match(line)
        if m:
            last = datetime.strptime(m.group(1), "%Y-%m-%d %H:%M:%S")
        if last is None or not (a <= last <= b + timedelta(seconds=5)) or any(w0 <= last <= w1 for w0, w1 in skip):
            continue
        if (m := PE.search(line)):
            pend[m.group(1)] = int(m.group(2))
        elif (m := EV.search(line)) and m.group(1) in pend:
            out["requests"] += 1
            out["prompt_processed"] += pend.pop(m.group(1))
            out["generated"] += int(m.group(2))
        elif (m := STOP.search(line)):
            out["context_total"] += int(m.group(1))
    return out


# ---------- development runs
def dev_checks(ctr, repo, case):
    """Hidden tests (per test method), the repo's own tests, committed, tests added, extras."""
    hidden = CASES / case / "hidden"
    dx(ctr, f"mkdir -p {repo}/_hidden_tests && touch {repo}/_hidden_tests/__init__.py")
    for f in hidden.glob("*.py"):
        dx(ctr, f"cat > {repo}/_hidden_tests/{f.name}", f.read_text())
    r = dx(ctr, f"cd {repo} && timeout 300 python3 -m unittest discover -s _hidden_tests -t . -v 2>&1 | tail -200")
    res = re.findall(r"^(test\w+) \(.*?\)(?: \.\.\.|\n.*?\.\.\.)? *(ok|FAIL|ERROR|skipped.*)$", r.stdout, re.M)
    if not res:   # e.g. import error: count every hidden test method as failed
        names = re.findall(r"def (test\w+)", "".join(f.read_text() for f in hidden.glob("*.py")))
        res = [(n, "ERROR") for n in names]
    dx(ctr, f"rm -rf {repo}/_hidden_tests")
    own = dx(ctr, f"cd {repo} && timeout 300 python3 -m unittest discover -s tests -q 2>&1 | tail -3")
    st = dx(ctr, f"cd {repo} && git status --porcelain | grep -v -e '^?? .orchestra' -e '^?? .worktrees' -e '__pycache__/' ; "
                 f"git log --oneline | wc -l; git diff --stat $(git rev-list --max-parents=0 HEAD) HEAD -- tests | tail -1; "
                 f"git branch --show-current; ls docs/plans 2>/dev/null | head -3")
    lines = st.stdout.strip().splitlines()
    checks = {f"hidden:{n}": s == "ok" for n, s in res}
    checks["own tests pass"] = own.returncode == 0 and "OK" in own.stdout
    checks["work committed on main, tree clean"] = (not any(l.startswith((" M", "M ", "A ", "??", " D")) for l in lines)
                                                   and "main" in lines and any(l.strip().isdigit() and int(l) > 1 for l in lines))
    checks["tests added under tests/"] = any("changed" in l for l in lines)
    if case.startswith("d3"):
        rd = dx(ctr, f"cd {repo} && grep -c 'TokenBucket' README.md").stdout.strip()
        checks["README has a usage example"] = rd.isdigit() and int(rd) > 0
    return checks, {"own_tests": own.stdout[-400:], "git": st.stdout[-800:], "hidden_raw": r.stdout[-3000:]}


def run_dev(a, case, pipe, out):
    ctr = container(DEV_CTR)
    rd = out / f"{case}__{pipe}"; rd.mkdir(parents=True, exist_ok=True)
    if (rd / "result.json").exists() and not a.force:
        return f"{rd.name}: done before"
    base = f"/tmp/e2e/{out.name}/{case}__{pipe}"; repo = f"{base}/repo"
    dx(ctr, f"rm -rf {base} && mkdir -p {base}")
    subprocess.run(["docker", "exec", "-i", "-u", "vscode", ctr, "bash", "-c", f"mkdir -p {repo} && tar -C {repo} -xf -"],
                   input=subprocess.run(["tar", "-C", str(CASES / case / "repo"), "-cf", "-", "."], capture_output=True).stdout)
    dx(ctr, f"cat > {repo}/SPEC.md", (CASES / case / "SPEC.md").read_text())
    setup = (f"cd {repo} && git init -q -b main && git add -A && git commit -qm 'initial' && "
             f"printf '.orchestra/\\n.worktrees/\\n' >> .git/info/exclude")
    if pipe in ("OC", "PI"):
        impl = "opencode" if pipe == "OC" else "pi"
        setup += (f" && mkdir -p .orchestra && printf '%s' "
                  + shlex.quote(json.dumps({"implementer": impl, "test_cmd": "python3 -m unittest discover -s tests -q"}))
                  + " > .orchestra/config.json")
    dx(ctr, setup)
    t0 = atlas_now()
    sessions, usage, cost, prompt, waits = [], {}, 0.0, PROMPTS[pipe], []
    for i in range(a.max_sessions + 3):
        s = claude_session(ctr, repo, prompt, a.timeout_min)
        sessions.append({k: v for k, v in s.items() if k != "model_usage"})
        add_usage(usage, s.get("model_usage", {})); cost += s.get("cost_usd", 0.0)
        if limited(s):   # resume after the reset; the waiting time is not counted
            w0 = atlas_now(); wait_for_reset(ctr, s.get("result") or s.get("error")); waits.append([w0, atlas_now()])
            run = dx(ctr, f"cd {repo} && ls -d .orchestra/*/ 2>/dev/null | head -1").stdout.strip().split("/")[1:2]
            prompt = (RESUME.format(run=run[0]) if pipe in ("OC", "PI") and run else
                      "Continue this task where it stopped (check the repo state first): " + PROMPTS[pipe])
            continue
        m = re.search(r"resume run `?([\w.-]+)`?", s.get("result", ""), re.I)
        if pipe not in ("OC", "PI") or not m or s.get("error") or len(sessions) >= a.max_sessions:
            break
        prompt = RESUME.format(run=m.group(1))
    t1 = atlas_now(); wall = sum(x.get("wall_s", 0) for x in sessions)
    checks, detail = dev_checks(ctr, repo, case)
    loc = local_tokens(t0, t1, a.server_log, waits) if pipe in ("OC", "PI") else None
    res = {"case": case, "pipe": pipe, "wall_s": wall, "sessions": sessions, "claude_usage": usage,
           "claude_cost_usd": round(cost, 4), "local": loc, "window": [t0, t1], "waits": waits, "checks": checks}
    (rd / "result.json").write_text(json.dumps(res, indent=2) + "\n")
    (rd / "detail.json").write_text(json.dumps(detail, indent=2) + "\n")
    board = dx(ctr, f"cd {repo} && cat .orchestra/*/board.md 2>/dev/null | head -60; git log --oneline | head -30").stdout
    (rd / "board-and-log.txt").write_text(board)
    p = sum(checks.values())   # wall = active time (sum of sessions), usage-limit waits excluded
    return f"{rd.name}: {p}/{len(checks)} checks, {wall}s, ${cost:.2f}, local {loc['generated'] if loc else 0} gen"


# ---------- research runs
def run_res(a, q, pipe, out):
    ctr = container(RESEARCH_CTR)
    rd = out / f"{q['id']}__{pipe}"; rd.mkdir(parents=True, exist_ok=True)
    if (rd / "result.json").exists() and not a.force:
        return f"{rd.name}: done before"
    ws = RESEARCH_WS
    run = f"{time.strftime('%Y-%m-%d-%H%M')}-e2e-{q['id']}-{pipe.lower()}"   # unique: a rerun never reuses a folder
    if pipe == "simple":
        report = f"{ws}/runs/{run}/report.md"
        dx(ctr, f"mkdir -p {ws}/runs/{run}")
        prompt = PROMPTS["simple"].format(q=q["question"], report=f"runs/{run}/report.md")
    else:
        report = f"{ws}/runs/{run}/report.md"
        impl = "opencode" if pipe == "OC" else "pi"
        dx(ctr, f"cd {ws} && mkdir -p runs && jq -n --arg i {impl} '{{implementer:$i}}' > runs/config.json")
        prompt = PROMPTS["ORES"].format(q=q["question"], run=run)
    t0 = atlas_now(); sessions, usage, cost, waits, s = [], {}, 0.0, [], {}
    for _ in range(4):
        s = claude_session(ctr, ws, prompt, a.timeout_min)
        sessions.append({k: v for k, v in s.items() if k != "model_usage"})
        add_usage(usage, s.get("model_usage", {})); cost += s.get("cost_usd", 0.0)
        if not limited(s):
            break
        w0 = atlas_now(); wait_for_reset(ctr, s.get("result") or s.get("error")); waits.append([w0, atlas_now()])
        prompt = f"Continue where you stopped (check runs/{run}/ first): " + prompt
    t1 = atlas_now(); wall = sum(x.get("wall_s", 0) for x in sessions)
    rep = dx(ctr, f"cat {report} 2>/dev/null").stdout or s.get("result", "")
    (rd / "report.md").write_text(rep)
    loc = local_tokens(t0, t1, a.server_log, waits) if pipe != "simple" else None
    res = {"case": q["id"], "pipe": pipe, "wall_s": wall, "sessions": sessions,
           "claude_usage": usage, "claude_cost_usd": round(cost, 4),
           "local": loc, "window": [t0, t1], "waits": waits, "run": run}
    (rd / "result.json").write_text(json.dumps(res, indent=2) + "\n")
    return f"{rd.name}: report {len(rep)} chars, {wall}s, ${res['claude_cost_usd']:.2f}"


def cmd_run(a):
    out = Path(a.out).resolve(); out.mkdir(parents=True, exist_ok=True)
    only = set(x for x in a.only.split(",") if x)
    dev = [(c.name, p) for c in sorted(CASES.glob("d*")) for p in DEV_PIPES]
    res = [(q, p) for q in json.loads((CASES / "research.json").read_text()) for p in RES_PIPES]
    pick = lambda k: not only or k in only
    simple = [("dev", c, p) for c, p in dev if p in ("A", "D") and pick(f"{c}:{p}")] + \
             [("res", q, p) for q, p in res if p == "simple" and pick(f"{q['id']}:{p}")]
    orch = [("dev", c, p) for c, p in dev if p in ("OC", "PI") and pick(f"{c}:{p}")] + \
           [("res", q, p) for q, p in res if p != "simple" and pick(f"{q['id']}:{p}")]

    def one(job):
        kind, c, p = job
        try:
            return run_dev(a, c, p, out) if kind == "dev" else run_res(a, c, p, out)
        except Exception as e:   # keep going; the report shows the gap
            return f"{kind} {c if kind == 'dev' else c['id']} {p}: FAILED {e!r}"

    # Claude-only runs in parallel with each other and with the orchestrated ones (they don't touch
    # the model server); orchestrated runs one at a time so the server-log window is theirs alone.
    with cf.ThreadPoolExecutor(a.parallel_simple + 1) as ex:
        fs = [ex.submit(lambda: [print(one(j), flush=True) for j in orch])]
        fs += [ex.submit(lambda j=j: print(one(j), flush=True)) for j in simple]
        for f in fs:
            f.result()


# ---------- grading (research) and report
def cmd_grade(a):
    out = Path(a.out).resolve()
    qs = {q["id"]: q for q in json.loads((CASES / "research.json").read_text())}

    def one(rd):
        r = json.loads((rd / "result.json").read_text())
        if (rd / "grading.json").exists() and not a.regrade:
            return
        q = qs[r["case"]]
        prompt = abeval.JUDGE_PROMPT.format(prompt=q["question"], answer=(rd / "report.md").read_text()[:60000],
                                            assertions="\n".join(f"- {x}" for x in q["assertions"]))
        for _ in range(3):
            j = abeval.claude(prompt, out, a.model, "")
            m = re.search(r"\{.*\}", j.get("result", ""), re.S)
            if m:
                try:
                    g = json.loads(m.group(0)); (rd / "grading.json").write_text(json.dumps(g, indent=2) + "\n")
                    print(rd.name, sum(x.get("passed", False) for x in g.get("assertion_results", [])), flush=True)
                    return
                except ValueError:
                    pass
        print(rd.name, "NOT GRADED", flush=True)

    rds = [rd for rd in sorted(out.iterdir()) if rd.is_dir() and rd.name.startswith("r") and (rd / "result.json").exists()]
    with cf.ThreadPoolExecutor(4) as ex:
        list(ex.map(one, rds))


def cmd_relocal(a):
    """Recount local-model tokens over each orchestrated run's whole window, usage-limit waits
    included: workers dispatched before a wait keep running during it, and nothing else uses the
    model then (orchestrated runs go one at a time). `local_during_waits` shows that part."""
    out = Path(a.out).resolve()
    for rd in sorted(out.iterdir()):
        f = rd / "result.json"
        if not f.exists():
            continue
        r = json.loads(f.read_text())
        if r.get("local") is None:
            continue
        full = local_tokens(*r["window"], a.server_log)
        if r.get("waits"):
            excl = local_tokens(*r["window"], a.server_log, r["waits"])
            r["local_during_waits"] = {k: full[k] - excl[k] for k in full}
        r["local"] = full
        f.write_text(json.dumps(r, indent=2) + "\n")
        print(rd.name, full["generated"], r.get("local_during_waits", {}).get("generated", 0))


def tok(u):
    keys = ("inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens")
    return {k: sum(m.get(k, 0) for m in u.values()) for k in keys}


def cmd_report(a):
    out = Path(a.out).resolve()
    rows = []
    for rd in sorted(out.iterdir()):
        if not (rd / "result.json").exists():
            continue
        r = json.loads((rd / "result.json").read_text())
        if "checks" in r:
            c = r["checks"]; passed, total = sum(c.values()), len(c)
            hid = [v for k, v in c.items() if k.startswith("hidden:")]
            extra = f"hidden {sum(hid)}/{len(hid)}"
        else:
            g = rd / "grading.json"
            ar = json.loads(g.read_text()).get("assertion_results", []) if g.exists() else []
            passed, total = sum(x.get("passed", False) for x in ar), len(ar) or None
            extra = ""
        t = tok(r["claude_usage"]); loc = r.get("local") or {}
        rows.append((r["case"], r["pipe"], r["wall_s"], len(r["sessions"]), t, r["claude_cost_usd"], loc, passed, total, extra))
    print("| Case | Pipeline | Time | Sessions | Claude in (uncached) | Claude cache read | Claude cache write | Claude out | Claude $ | Local prompt (processed) | Local generated | Checks |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for case, pipe, wall, ns, t, cost, loc, p, tot, extra in rows:
        print(f"| {case} | {pipe} | {wall // 60}m{wall % 60:02d}s | {ns} | {t['inputTokens']:,} | {t['cacheReadInputTokens']:,} | "
              f"{t['cacheCreationInputTokens']:,} | {t['outputTokens']:,} | {cost:.2f} | {loc.get('prompt_processed', 0):,} | "
              f"{loc.get('generated', 0):,} | {p}/{tot} {extra} |")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest="cmd", required=True)
    r = sp.add_parser("run"); r.add_argument("--out", required=True); r.add_argument("--only", default="")
    r.add_argument("--parallel-simple", type=int, default=2); r.add_argument("--max-sessions", type=int, default=6)
    r.add_argument("--timeout-min", type=int, default=120); r.add_argument("--force", action="store_true")
    r.add_argument("--server-log", default="~/.lmstudio/server-logs/$(date +%Y-%m)/*.log",
                   help="model-server log files on E2E_MODEL_HOST (llama.cpp slot timings)")
    g = sp.add_parser("grade"); g.add_argument("--out", required=True); g.add_argument("--model", default="opus")
    g.add_argument("--regrade", action="store_true")
    p = sp.add_parser("report"); p.add_argument("--out", required=True)
    l = sp.add_parser("relocal"); l.add_argument("--out", required=True)
    l.add_argument("--server-log", default="~/.lmstudio/server-logs/$(date +%Y-%m)/*.log")
    a = ap.parse_args()
    {"run": cmd_run, "grade": cmd_grade, "report": cmd_report, "relocal": cmd_relocal}[a.cmd](a)


if __name__ == "__main__":
    main()
