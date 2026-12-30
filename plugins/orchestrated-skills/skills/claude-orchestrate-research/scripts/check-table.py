#!/usr/bin/env python3
"""check-table.py: are the values in a report's tables on the pages the researcher read? Code only, no model.

  check-table.py check REPORT.md LOG.jsonl...            one line per doubtful row + what the pages say; exit 1 if any
  check-table.py blanks REPORT.md                        long tables with over a tenth of their cells empty, per column; exit 1 if any
  check-table.py count REPORT.md                         does a long table have as many rows as the text says? exit 1 if not
  check-table.py add REPORT.md REPLY.md                  REPORT with the rows of REPLY that it doesn't have yet
  check-table.py merge REPORT.md REPLY.md                REPORT with the rows of REPLY put in place of the same rows
  check-table.py note  REPORT.md LOG.jsonl...            REPORT with a list of the values still not found

A long run can outgrow the model's window; its early pages are then summarised and the model may fill the gaps from
memory (2026-12-29: 26 of 50 drug names in a 111-row table were invented). The pages are still in pi's log.
A value counts as found when it stands near its row's name (same line in a table, else within NEAR characters), or near
two more values of its row.
Checked: names, dates, identifiers, decimals and numbers from 1000 up. Not checked: yes/no, words of judgement,
long text (over MAX_WORDS words: a comparison grid, not a list), small whole numbers and calculated columns; tables under
MIN_ROWS rows, often grids with the items as columns and written while the pages are still in view.
"""
import json, re, sys, unicodedata

NEAR, MIN_ROWS, MAX_ROWS, MAX_WORDS, COUNT_ROWS = 3000, 12, 60, 12, 20
MONTHS = {m: i + 1 for i, m in enumerate("jan feb mar apr may jun jul aug sep oct nov dec".split())}
MON = r"(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?"
SKIP = re.compile(r"not (?:found|given|applicable|available|reported|listed|stated)|none|unknown|n/?a|tbd|yes|no|true|false|priority|standard|-+|\?+")
CALCULATED = re.compile(r"\b(?:days?|age|diff\w*|total|sum|count|average|mean|ratio of|change|source|link|url|reference|notes?|comment\w*|why|verdict)\b")
COMMON = set("about after above before below first second third other under since until which where there their these those only with without from into tablet tablets injection capsule capsules sodium chloride acid placebo versus standard priority approved approval months weeks years".split())


def norm(t):
    t = unicodedata.normalize("NFKC", t).lower()
    t = re.sub(r"[‐‑‒–—−]", "-", t).replace("·", ".").replace("’", "'")
    t = re.sub(r"[*`\\]", "", t)
    t = re.sub(r"(?<=\d),(?=\d{3}(?!\d))", "", t)
    iso = lambda y, m, d: f"{int(y):04d}-{int(m):02d}-{int(d):02d}"
    ok = lambda m, d: 1 <= int(m) <= 12 and 1 <= int(d) <= 31
    t = re.sub(r"(?<![\d/])(\d{1,2})/(\d{1,2})/(20\d\d|19\d\d)(?!\d)", lambda k: iso(k[3], k[1], k[2]) if ok(k[1], k[2]) else k[0], t)
    t = re.sub(r"(?<!\d)((?:19|20)\d\d)([01]\d)([0-3]\d)(?!\d)", lambda k: iso(k[1], k[2], k[3]) if ok(k[2], k[3]) else k[0], t)
    t = re.sub(rf"\b{MON}\s+(\d{{1,2}})(?:st|nd|rd|th)?,?\s+((?:19|20)\d\d)\b", lambda k: iso(k[3], MONTHS[k[1]], k[2]), t)
    return re.sub(rf"(?<!\d)(\d{{1,2}})(?:st|nd|rd|th)?\s+(?:of\s+)?{MON},?\s+((?:19|20)\d\d)\b", lambda k: iso(k[3], MONTHS[k[2]], k[1]), t)


def cells(line):
    return [c.strip() for c in re.split(r"(?<!\\)\|", line.strip().strip("|"))]


def plain(cell):
    cell = re.sub(r"\[([^\]]*)\]\((?:[^()]|\([^()]*\))*\)", r"\1", cell)   # the address may hold (…) itself
    return re.sub(r"<[^>]*>|https?://\S+", " ", cell).strip()


def is_row(line):
    return line.lstrip().startswith("|")


def label(cs):
    """(index, text) of the cell that names the row: the first one that isn't just a running number."""
    for i, c in enumerate(cs[:2]):
        t = re.sub(r"\s*[(\[].*", "", norm(plain(c))).strip(" .:")
        if re.search(r"[a-z]", t) or re.search(r"\d{4}", t):
            return i, t
    return 0, ""


def tables(text):
    """-> [(header cells, [(line number, cells)])]"""
    out, lines, i = [], text.splitlines(), 0
    while i < len(lines):
        if is_row(lines[i]) and i + 1 < len(lines) and re.fullmatch(r"\s*\|?[\s:|-]*-[\s:|-]*", lines[i + 1]):
            head, rows, j = cells(lines[i]), [], i + 2
            while j < len(lines) and is_row(lines[j]):
                rows.append((j, cells(lines[j]))); j += 1
            out.append((head, rows)); i = j
        else:
            i += 1
    return out


def atoms(cell):
    """The checkable values of a cell, normalised."""
    t = norm(plain(cell)).strip(" .")
    if not t or SKIP.fullmatch(re.sub(r"\s*\(.*", "", t)) or t.startswith("not "):
        return []
    if len(re.findall(r"[a-z]{2,}", t)) > MAX_WORDS:
        return []
    dates = re.findall(r"\d{4}-\d\d-\d\d", t)
    rest = re.sub(r"\d{4}-\d\d-\d\d", " ", t)
    nums = [n for n in re.findall(r"(?<![\w.])\d+(?:\.\d+)*(?![\w]|\.\d)", rest) if "." in n or int(n) >= 1000]
    ids = re.findall(r"\b(?:nct|cve-\d{4}-|cwe-)\d+\b", rest)
    words = [w for w in re.findall(r"[a-z][a-z']{4,}", re.sub(r"\([^)]*\)", " ", rest)) if w not in COMMON]
    if len(re.findall(r"[a-z]+", rest)) > 6:
        words = []
    return dates + nums + ids + ([max(words, key=len)] if words else [])


def loose(term):
    """A name as a pattern: spaces and hyphens are the same thing."""
    return r"(?<![a-z0-9])" + r"[\s-]*".join(re.escape(p) for p in re.split(r"[\s-]+", term) if p) + r"(?![a-z0-9]|\.\d)"


class Pages:
    def __init__(self, logs):
        seen, self.pages = set(), []
        for log in logs:
            for line in open(log, encoding="utf-8", errors="replace"):
                if not line.startswith('{"type":"tool_execution_end"'):
                    continue
                try:
                    e = json.loads(line)
                    t = "\n".join(c.get("text", "") for c in e["result"]["content"] if c.get("type") == "text")
                except (ValueError, KeyError, TypeError):
                    continue
                if not e.get("isError") and t not in seen:
                    seen.add(t); self.pages.append(norm(t))
        self.memo = {}

    def around(self, name):
        """Every passage near this name: its own line in a table, else NEAR characters each way."""
        if name not in self.memo:
            rx, out = re.compile(loose(name)), []
            for p in self.pages:
                last = -1
                for m in rx.finditer(p):
                    a, b = p.rfind("\n", 0, m.start()) + 1, p.find("\n", m.end())
                    b = len(p) if b < 0 else b
                    if p.count("|", a, b) < 2 or b - a > NEAR:
                        if m.start() < last:       # inside the passage already taken
                            continue
                        a, b = max(0, m.start() - NEAR), m.end() + NEAR
                        last = m.start() + NEAR // 2
                    out.append((p[a:b], m.start() - a))
            self.memo[name] = out
        return self.memo[name]


def has(passages, value):
    rx = re.compile(loose(value) if not value[0].isdigit() else r"(?<![\d.])" + re.escape(value) + r"0*(?!\d|\.\d)")
    return any(rx.search(t) for t, _ in passages)


def together(pages, value, others):
    """Two or more of the row's other values stand near this one: the item's own page, which may not use its short name."""
    return len(others) > 1 and any(sum(has([p], o) for o in others) > 1 for p in pages.around(value))


def check(report, pages):
    """-> [(line number, row name, [(column, cell)], hint)], for tables of MIN_ROWS rows and more"""
    bad = []
    for head, rows in tables(report):
        if len(rows) < MIN_ROWS:
            continue
        names = [n for _, cs in rows for n in [label(cs)[1]] if len(n) > 2]
        if sum(not pages.around(n) for n in names) > len(names) / 2:
            continue        # rows named in the report's own words: nothing to compare with
        for no, cs in rows:
            at, name = label(cs)
            if len(name) < 3:
                continue
            near = pages.around(name)
            ids = [x for c in cs[at + 1:] for x in re.findall(r"(?<![\w.])\d{5,}(?![\w.])|\bnct\d+|\bcve-\d+-\d+", norm(plain(c)))]
            more = [p for x in ids if has(near, x) for p in pages.around(x)]
            if not near and sum(bool(atoms(c)) for c in cs[at + 1:]) < 2:
                continue        # a "not found" row, or a table of properties whose labels are the report's own
            wrong, row = [], {v for c in cs[at + 1:] for v in atoms(c)}
            for i, c in enumerate(cs):
                col = norm(plain(head[i])) if i < len(head) else ""
                if i <= at or CALCULATED.search(col):
                    continue
                if any(not has(near, v) and not has(more, v) and not together(pages, v, row - {v}) for v in atoms(c)):
                    wrong.append((plain(head[i]) if i < len(head) else "?", plain(c)))
            if wrong:
                bad.append((no, plain(cs[at]), wrong, hint(near)))
    return bad


def hint(near):
    """The most telling passage: a table line if there is one, else the text around the name."""
    rows = [t for t, _ in near if t.count("|") >= 2 and len(t) < 600]
    if rows:
        return " / ".join(dict.fromkeys(r.strip() for r in rows[:3]))
    return re.sub(r"\s+", " ", " … ".join(t[max(0, k - 60):k + 240] for t, k in near[:2]))


def merge(report, reply):
    lines, new = report.splitlines(), {}
    for l in reply.splitlines():
        if is_row(l):
            cs = cells(l); new[(len(cs), label(cs)[1])] = l.strip()
    done = 0
    for _, rows in tables(report):
        for no, cs in rows:
            l = new.get((len(cs), label(cs)[1]))
            if l and label(cs)[1] and l != lines[no].strip():
                lines[no] = l; done += 1
    print(f"{done} rows replaced", file=sys.stderr)
    return "\n".join(lines) + "\n"


def note(report, bad):
    text = [x for n, _, said in count(report) for x in ("", f"**Row count.** The long table has {n} rows, but the text says {' and '.join(map(str, said))}: a row may be missing.")]
    if not bad and not text:
        return report
    if bad:
        text += ["", "**Automatic check.** These table values were not found next to their row's name on any page read for this report; check them before use:", ""]
    text += [f"- {n}: " + "; ".join(f"{c} \"{v}\"" for c, v in w) for _, n, w, _ in bad[:MAX_ROWS]]
    if len(bad) > MAX_ROWS:
        text.append(f"- and {len(bad) - MAX_ROWS} more rows")
    return insert(report, text)


def insert(report, text):
    """The report with these lines at the end of its "Not verified" part."""
    lines = report.rstrip("\n").splitlines()
    at = next((i for i, l in enumerate(lines) if re.match(r"##+ +not verified", l, re.I)), None)
    if at is None:
        lines += ["", "## Not verified"]; end = len(lines)
    else:
        end = next((i for i in range(at + 1, len(lines)) if re.match(r"##? ", lines[i])), len(lines))
        while not lines[end - 1].strip():
            end -= 1
    return "\n".join(lines[:end] + text + ([""] if end < len(lines) else []) + lines[end:]) + "\n"


VOID = re.compile(r"\W*|\W*(?:not (?:found|verified|known|confirmed|checked|available)|unknown|unverified|n/?a|nf|tbd)\b.{0,25}")
NUM = r"(?<![\w.,/-])(\d{2,4})(?![\w/%]|[.,]\d|-\d)"
TOTAL = [re.compile(NUM + r"\W{1,3}(?:[a-z]+\W+){0,3}(?:rows|in total|altogether|in all)\b"),      # "111 rows", "46 drugs in total"
         re.compile(r"(?<!make the )(?<!makes the )\btotals?\b\W{0,4}(?:[a-z]+\W+){0,4}" + NUM)]      # "Total: 46"; not "would make the total 33"


def real(head, rows):
    """The rows of items that exist: not those with nothing but blanks beside the name (one value at most)."""
    out = []
    for no, cs in rows:
        rest = [c for i, c in enumerate(cs) if i > label(cs)[0]]
        if sum("http" not in c and bool(VOID.fullmatch(norm(plain(c)).strip())) for c in rest) < max(1, len(rest) - 2):
            out.append((no, cs))
    return out


def count(report):
    """-> [(rows, {year: rows}, totals the text gives)] for long tables whose row count the text contradicts: it names a
    total close to the count (within a tenth), and nowhere the count itself."""
    prose = "\n".join(l for l in report.splitlines() if not is_row(l))
    prose = re.sub(r"\d{4}-\d\d-\d\d", " ", norm(re.sub(r"\]\([^)]*\)|https?://\S+", " ", prose)))
    prose = re.sub(r"\b(?:19|20)\d\d\b", " ", prose)
    said = {int(n) for rx in TOTAL for n in rx.findall(prose)}
    out = []
    for head, rows in tables(report):
        got = real(head, rows); n = len(got)
        close = sorted(s for s in said if s != n and abs(s - n) <= max(1, n // 10))
        if n < COUNT_ROWS or n in said or not close:
            continue
        years = {}
        for _, cs in got:
            y = next((x[:4] for c in cs for x in re.findall(r"\b(?:19|20)\d\d-\d\d-\d\d\b", norm(plain(c)))), None)
            if y:
                years[y] = years.get(y, 0) + 1
        out.append((n, years, close))
    return out


def add(report, reply):
    lines = report.splitlines()
    long = [(h, r) for h, r in tables(report) if len(r) >= MIN_ROWS]
    if not long:
        return report
    head, rows = max(long, key=lambda t: len(t[1]))
    have, new = {label(cs)[1] for _, cs in rows}, []
    for l in reply.splitlines():
        if is_row(l) and not re.fullmatch(r"[\s|:-]+", l):
            cs = cells(l); name = label(cs)[1]
            if len(cs) == len(head) and name and name not in have and name != label(head)[1]:
                have.add(name); new.append(l.strip())
    at = max(no for no, _ in real(head, rows) or rows) + 1
    print(f"{len(new)} rows added", file=sys.stderr)
    return "\n".join(lines[:at] + new + lines[at:]) + "\n"


def blanks(report):
    """-> [(rows, empty cells, all cells, {column: empty})]; rows with nothing but blanks (an item that doesn't exist) don't count"""
    out = []
    for head, rows in tables(report):
        if len(rows) < MIN_ROWS:
            continue
        cols, cells_, empty = {}, 0, 0
        for _, cs in rows:
            at = label(cs)[0]
            rest = [(plain(head[i]) if i < len(head) else "?", "link" if "http" in c else norm(plain(c)).strip()) for i, c in enumerate(cs) if i > at]
            void = [c for c, t in rest if re.fullmatch(r"\W*|\W*(?:not (?:found|verified|known|confirmed|checked|available)|unknown|unverified|n/?a|nf|tbd)\b.{0,25}", t)]
            if len(void) >= len(rest) - 1:
                continue
            cells_ += len(rest); empty += len(void)
            for c in void:
                cols[c] = cols.get(c, 0) + 1
        if empty > cells_ / 10:
            out.append((len(rows), empty, cells_, cols))
    return out


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "blanks":
        found = blanks(open(sys.argv[2], encoding="utf-8").read())
        for n, e, a, cols in found:
            print(f"{e} of {a} cells in the table of {n} rows: " + ", ".join(f"{c} {k}" for c, k in sorted(cols.items(), key=lambda x: -x[1])))
        sys.exit(1 if found else 0)
    if len(sys.argv) == 3 and sys.argv[1] == "count":
        found = count(open(sys.argv[2], encoding="utf-8").read())
        for n, years, said in found:
            print(f"the table has {n} rows" + (" (by the first date in each row: " + ", ".join(f"{y}: {k}" for y, k in sorted(years.items())) + ")" if len(years) > 1 else "")
                  + f", the text says {' and '.join(map(str, said))}")
        sys.exit(1 if found else 0)
    if len(sys.argv) < 4 or sys.argv[1] not in ("check", "merge", "add", "note"):
        sys.exit(__doc__)
    cmd, report = sys.argv[1], open(sys.argv[2], encoding="utf-8").read()
    if cmd == "merge":
        sys.stdout.write(merge(report, open(sys.argv[3], encoding="utf-8").read())); return
    if cmd == "add":
        sys.stdout.write(add(report, open(sys.argv[3], encoding="utf-8").read())); return
    bad = check(report, Pages(sys.argv[3:]))
    if cmd == "note":
        sys.stdout.write(note(report, bad)); return
    for _, n, w, h in bad[:MAX_ROWS]:
        print(f"- {n}: " + "; ".join(f"{c} = \"{v}\"" for c, v in w) + (f"\n  pages say: {h}" if h else "\n  this name is on no page you read"))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
