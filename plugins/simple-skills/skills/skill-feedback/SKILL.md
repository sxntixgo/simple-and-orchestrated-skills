---
name: skill-feedback
description: Records a skill failure as a structured feedback note (skill and version, task, expected vs actual, quoted evidence, root cause, proposed change and eval case) for the next upgrade of that skill, without editing the skill. Use when a skill gave a wrong or poor result, the user says a skill failed or "note this for the skill", or a review or retro finds a skill-caused mistake.
---

# Skill feedback

Turn "the skill got this wrong" into a note the next skill upgrade can act on and test. You
write notes; you never change the skill (`skill-creator` does that later, with an eval per note).

## Scope
DOES: one note per distinct failure in `.claude-skills-work/skill-feedback/<skill>/`.
Does NOT: edit `SKILL.md`, evals or scripts; blame the skill without evidence; merge unrelated
failures into one note.

## Steps (TodoWrite items; the note file is the checkpoint)
1. **Identify the skill and version:** the skill's name (folder) and the plugin version from its
   `.claude-plugin/plugin.json`, or `unknown`. Several skills failed → one note each.
2. **Collect evidence:** quote the exact lines (output, log, review note, user's words) with
   their path or `file:line`. No evidence available → say so in the note; never invent it.
3. **Classify the root cause** (one):
   - `skill-gap`: the skill's instructions were missing, wrong or ambiguous (quote the line).
   - `model`: the skill said the right thing and the model didn't follow it (quote both).
   - `environment`: tools, permissions, network, missing dependency, wrong input.
   - `spec`: the task given to the skill was wrong or incomplete.
   Only `skill-gap` and `model` lead to a skill change; say so for the others.
4. **Propose:** the smallest change (which section, what wording), and one eval case that
   fails today and passes after the change (prompt + 2–3 evidence-only assertions).
5. **Write** `.claude-skills-work/skill-feedback/<skill>/<YYYY-MM-DD>-<slug>.md` in the format
   below (`status: open`) and reply with its path and the one-line summary.

## Note format
```markdown
---
skill: <name>
version: <plugin version or unknown>
date: <YYYY-MM-DD>
status: open          # open → accepted → resolved (<commit>) | rejected (<reason>)
cause: skill-gap | model | environment | spec
---
# <one-line summary>
## Task
What the skill was asked to do (1–3 lines).
## Expected vs actual
- Expected: …
- Actual: …
## Evidence
- `<path or file:line>`: "<quote>"
## Root cause
Why, with the skill's line quoted when the cause is skill-gap or model.
## Proposed change
<section> — <new or changed wording>
## Eval case
- prompt: …
- assertions: …; …
```

## Red flags
| If you notice… | Do this |
|---|---|
| Editing the skill "while you're at it" | Stop; the note is the output |
| A cause with no quoted evidence | Quote it, or write "no evidence" and lower the claim |
| `skill-gap` without quoting the skill's line | Quote it, or it's `model`/`spec` |
| One note covering three failures | Split it: one failure, one note, one eval case |
| A proposed change with no eval case | Add the case that would have caught it |

## Done when
Each failure has a note with evidence, one cause, a proposed change and an eval case, and the
reply lists the note paths.
