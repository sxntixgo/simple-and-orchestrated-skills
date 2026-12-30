#!/usr/bin/env python3
"""check-cites.py: are the quotes and numbers in a report on the pages it cites? Code only, no model.

  check-cites.py check REPORT.md SAVE.json LOG.jsonl...   a numbered list of doubtful passages + what the pages say; exit 1 if any
  check-cites.py merge REPORT.md SAVE.json REPLY.md       REPORT with the corrected passages ("3: new text") put in place
  check-cites.py note  REPORT.md LOG.jsonl...             REPORT with a list of what is still unconfirmed

Checked, in every sentence or table row that has a link:
- a quote of MIN_WORDS words or more: its words must stand, in order, on a page cited there ("…" and [insertions] split it);
- percentages, decimals and numbers from 1000 up: on any page read at all (a number is easily cited one link off, and a
  wrong link is a smaller fault than an invented number).
Not checked: the report's own arithmetic, years, dates and versions, pages that were never read, claims in plain words.
"""
import difflib, importlib.util, json, os, re, sys

spec = importlib.util.spec_from_file_location("check_table", os.path.join(os.path.dirname(os.path.abspath(__file__)), "check-table.py"))
T = importlib.util.module_from_spec(spec); sys.dont_write_bytecode = True; spec.loader.exec_module(T)

MIN_WORDS, MAX_ITEMS = 4, 25      # a quote shorter than ELSEWHERE words may stand on many pages
ELSEWHERE = 6
URL = re.compile(r"https?://[^\s<>|\]\"'`]+")
LINK = re.compile(r"\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\((https?://(?:[^()\s]|\([^()]*\))*)\)")
QUOTE = re.compile(r"“([^”\n]{8,600})”|(?<![\w\"])\"(?=\S)([^\"\n]{8,600}?)(?<=\S)\"(?!\w)")
OWN = re.compile(r"≈|\+|\bmy (?:own )?(?:arithmetic|calculation|tally|count|estimate)|calculat|comput|works? out|derived|\bi (?:counted|added|summed)|\bsum of\b|[=×÷]|\bdiffer|\bratio\b|\bper cent of\b|\baverage\b")
STOP = re.compile(r"^##+ +(?:not verified|notes)\b", re.I)


def address(u):
    u = re.sub(r"^https?://(?:www\.)?", "", u.rstrip(".,;:*").split("#")[0]).lower()
    u = re.sub(r"\?(?:attachment|utm_[^&]*|rfr_[^&]*)(?:&.*)?$", "", u)      # the same page
    u = re.sub(r"^arxiv\.org/(?:html|pdf)/", "arxiv.org/abs/", u)
    return re.sub(r"(?:v\d+)?(?:\.pdf)?$", "", u.rstrip(")")).rstrip("/") if u.startswith("arxiv.org") else u.rstrip(")").rstrip("/")


def words(t):
    return " ".join(re.findall(r"[^\W_]+", re.sub(r"(?<=[a-z])-\s*\n\s*(?=[a-z])", "", T.norm(re.sub(r"\]\([^)]*\)", " ", t))).replace("'", "")))


def close(p, t):
    """A long quote with a word changed, dropped or added (1 in 8): still that passage. Never a changed number or negation."""
    ws = p.split(); n = len(ws); spare = n // 8
    if not spare:
        return False
    for k in range(0, n - 2):
        at = t.find(" " + " ".join(ws[k:k + 3]) + " ")
        while at >= 0:
            near = t[max(0, at - 12 * (k + 2)):at + 14 * (n - k + 2)].split()
            m = difflib.SequenceMatcher(None, ws, near, autojunk=False)
            same = sum(b.size for b in m.get_matching_blocks())
            lost = [w for tag, a, b, _, _ in m.get_opcodes() if tag in ("replace", "delete") for w in ws[a:b]]
            if n - same <= spare and not any(re.search(r"\d", w) or w in ("not", "no", "never", "without") for w in lost):
                return True
            at = t.find(" " + " ".join(ws[k:k + 3]) + " ", at + 1)
        if k >= spare * 4:
            break
    return False


class Read:
    """What the researcher saw, per address: pages, and each search result under its own address."""
    def __init__(self, logs):
        self.by, self.link, asked, alltext = {}, {}, {}, []      # link: the address as it was written, to put in a report
        for log in logs:
            for line in open(log, encoding="utf-8", errors="replace"):
                if not line.startswith(('{"type":"tool_execution_end"', '{"type":"tool_execution_start"', '{"type":"message_end"')):
                    continue
                try:
                    e = json.loads(line)
                    if e["type"] == "message_end":        # the question itself may be quoted
                        m = e.get("message") or {}
                        if m.get("role") == "user" and log == logs[0]:
                            c = m["content"]; alltext.append(c if isinstance(c, str) else "\n".join(x.get("text", "") for x in c))
                        continue
                    if e["type"].endswith("start"):
                        asked[e["toolCallId"]] = str((e.get("args") or {}).get("command", "")); continue
                    t = "\n".join(c.get("text", "") for c in e["result"]["content"] if c.get("type") == "text")
                except (ValueError, KeyError, TypeError):
                    continue
                if e.get("isError"):
                    continue
                alltext.append(t)
                cmd = asked.get(e.get("toolCallId"), ""); alltext.append(cmd)
                if re.match(r"\s*(?:fetch-text|fetch-media)\b", cmd) or t.startswith("SOURCE: "):
                    for u in set(URL.findall(cmd)[:1] + re.findall(r"^SOURCE: (\S+)", t, re.M) + re.findall(r"^url: \"?(https?://[^\s\"]+)", t[:1500], re.M)):
                        self.by.setdefault(address(u), []).append(t); self.link.setdefault(address(u), u)
                else:
                    for part in re.split(r"\n(?=\d+\. )", t):
                        u = URL.search(part)
                        if u:
                            self.by.setdefault(address(u[0]), []).append(part); self.link.setdefault(address(u[0]), u[0])
        self.words = {u: " " + " | ".join(words(t) for t in ts) + " " for u, ts in self.by.items()}
        self.all = " " + " | ".join(words(t) for t in alltext) + " "
        self.norm = "\n".join(T.norm(t) for t in alltext)

    def quote(self, q, urls):
        """'' = on a cited page; an address = only on that page; None = nowhere"""
        parts = [w for p in re.split(r"…|\.{3,}|\[[^\]]*\]| / ", q) for w in [words(p)] if len(w.split()) > 1] or [words(q)]
        on = lambda t: all(f" {p} " in t or close(p, t) for p in parts)
        if any(on(self.words.get(u, "")) for u in urls):
            return ""
        return next((u for u, t in self.words.items() if on(t)), "" if on(self.all) else None)

    def number(self, n):
        v = n.strip("%")
        forms = {v, v.rstrip("0").rstrip(".") if "." in v else v}
        return any(re.search(r"(?<![\d.])" + re.escape(f) + (r"0*" if "." in f else "") + r"(?!\d|\.\d)", self.norm) for f in forms)

    def nearest(self, q, urls):
        """The passage on the cited pages that shares most words with the quote."""
        want, best = set(w for w in words(q).split() if len(w) > 3), (0, "")
        for u in urls:
            for t in self.by.get(u, []):
                t = re.sub(r"\s+", " ", t)
                for k in range(0, len(t), 150):
                    got = len(want & set(words(t[k:k + 300]).split()))
                    if got > best[0]:
                        best = (got, t[k:k + 300])
        return best[1] if best[0] >= max(2, len(want) / 3) else ""


def passages(report):
    """-> [(line number, start, end, text, a calculated column?, addresses cited in the line)]: cells of a table row, sentences of other lines"""
    out, calc = [], {}
    for head, rows in T.tables(report):
        for no, _ in rows:
            calc[no] = [bool(T.CALCULATED.search(T.norm(T.plain(h)))) for h in head]
    for no, line in enumerate(report.splitlines()):
        if STOP.match(line):
            break
        if line.startswith("#"):
            continue
        every = [address(m[2]) for m in LINK.finditer(line)] or [address(u) for u in URL.findall(line)]
        if not every:
            continue
        if T.is_row(line):
            cuts = [m.start() for m in re.finditer(r"(?<!\\)\|", line)] + [len(line)]
            spans = [(a + 1, b) for a, b in zip(cuts, cuts[1:])]
        else:
            mask = LINK.sub(lambda m: "x" * len(m[0]), URL.sub(lambda m: "x" * len(m[0]), line)) if not LINK.search(line) else LINK.sub(lambda m: "x" * len(m[0]), line)
            ends = [m.end() for m in re.finditer(r"[.!?][\"”)*]*\s+(?=[\"“*(\[]*[A-Z0-9])", mask)] + [len(line)]
            spans = list(zip([0] + ends, ends))
        for i, (a, b) in enumerate(spans):
            t = line[a:b]
            if t.strip():
                own = [address(m[2]) for m in LINK.finditer(t)] or [address(u) for u in URL.findall(t)]
                out.append((no, a, b, t, i < len(calc.get(no, [])) and calc[no][i], every))
    return out


def numbers(t):
    t = T.norm(LINK.sub(lambda m: " " if m[1].startswith("http") else m[1], t))
    t = re.sub(r"https?://\S+|\d{4}-\d\d(?:-\d\d)?|\b(?:v|version|section|table|figure|art(?:icle)?s?\.?|§)\s*\d[\d.]*|\b[a-z]+[-_/]?\d[\w.-]*|\d+(?:\.\d+){2,}", " ", t)
    out = []
    for m in re.finditer(r"(?<![\w.$€£-])[$€£]?(\d+(?:\.\d+)?)(\s?%)?(?![\w]|\.\d)", t):
        v = m[1]
        if m[2] or "." in v or int(v) >= 1000 and not re.fullmatch(r"(?:19|20)\d\d", v):
            out.append(v + ("%" if m[2] else ""))
    return list(dict.fromkeys(out))


def line_numbers(line):
    return [float(x) for x in re.findall(r"(?<![\w.])\d+(?:\.\d+)?", T.norm(re.sub(r"https?://\S+", " ", line)))][:60]


def summed(n, others):
    """The report's own sum or difference of two numbers in the same line."""
    v = float(n.strip("%")); xs = [x for x in others if x and x != v]
    return any(abs(x + y - v) < 0.051 and (x + y - v) ** 2 < 1e-6 or abs(abs(x - y) - v) < 1e-6 for i, x in enumerate(xs) for y in xs[i + 1:])


def check(report, read):
    """-> [(line number, start, end, passage, [what is wrong], hint)]"""
    bad, lines = [], report.splitlines()
    for no, a, b, t, calc, every in passages(report):
        wrong, hint = [], ""
        known = [u for u in every if u in read.by]
        for m in QUOTE.finditer(LINK.sub(lambda k: " " * len(k[0]) if k[1].startswith("http") else k[0], t)):
            q = m[1] or m[2]
            if len(words(q).split()) < MIN_WORDS or not known:
                continue
            at = read.quote(q, every)
            if at is None:
                wrong.append(f'the quote "{q}" is on no page you read'); hint = hint or read.nearest(q, every)
            elif at and len(words(q).split()) >= ELSEWHERE:
                wrong.append(f'the quote "{q}" is not on the page cited, but on {read.link[at]}')
        if known and not calc and not OWN.search(t.lower()):
            for n in numbers(t):
                if not read.number(n) and not summed(n, line_numbers(lines[no])):
                    wrong.append(f"the number {n} is on no page you read")
        if wrong:
            bad.append((no, a, b, t.strip(), wrong, hint))
    return bad


def merge(report, bad, reply):
    """Each "N: text" of the reply in place of passage N, if it can stand there."""
    lines, done = report.splitlines(), 0
    new = {int(m[1]): m[2].strip() for m in re.finditer(r"^\s*\**(\d+)\**\s*[:.)]\s*(.+)$", reply, re.M)}
    for i, (no, a, b, t, _, _) in sorted(enumerate(bad[:MAX_ITEMS], 1), key=lambda x: (-x[1][0], -x[1][1])):
        n = new.get(i, "")
        if not n or n == t or re.fullmatch(r"\W*(?:keep|unchanged|ok|no change)\W*", n, re.I) or lines[no][a:b].strip() != t:
            continue
        if T.is_row(lines[no]):
            n = re.sub(r"^\||\|$", "", n).strip()
            if re.search(r"(?<!\\)\|", n):
                continue
        if not n or len(n) > 2 * len(t) + 300 or len(n) < len(t) / 5 or URL.search(t) and not URL.search(n):
            continue
        was = lines[no][a:b]; k = was.index(t)
        lines[no] = lines[no][:a] + was[:k] + n + was[k + len(t):] + lines[no][b:]; done += 1
    print(f"{done} passages replaced", file=sys.stderr)
    return "\n".join(lines) + "\n"


def note(report, bad):
    if not bad:
        return report
    short = lambda t: (lambda s: s if len(s) < 140 else s[:140].rsplit(" ", 1)[0] + " …")(re.sub(r"\s+", " ", T.plain(t)))
    text = ["", "**Automatic check of quotes and numbers.** Compared with the pages read for this report; check these before use:", ""]
    text += [f"- {short(t)}: " + "; ".join(w).replace("you read", "read") for _, _, _, t, w, _ in bad[:MAX_ITEMS]]
    if len(bad) > MAX_ITEMS:
        text.append(f"- and {len(bad) - MAX_ITEMS} more passages")
    return T.insert(report, text)


def main():
    if len(sys.argv) < 4 or sys.argv[1] not in ("check", "merge", "note"):
        sys.exit(__doc__)
    report = open(sys.argv[2], encoding="utf-8").read()
    if sys.argv[1] == "merge":
        with open(sys.argv[3], encoding="utf-8") as f, open(sys.argv[4], encoding="utf-8") as g:
            sys.stdout.write(merge(report, json.load(f), g.read()))
        return
    if sys.argv[1] == "note":
        sys.stdout.write(note(report, check(report, Read(sys.argv[3:])))); return
    bad = check(report, Read(sys.argv[4:]))
    with open(sys.argv[3], "w", encoding="utf-8") as f:
        json.dump(bad, f)
    for i, (no, _, _, t, w, h) in enumerate(bad[:MAX_ITEMS], 1):
        print(f"{i}. {t}\n   doubtful: " + "; ".join(w) + (f"\n   the page says: {h}" if h else ""))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
