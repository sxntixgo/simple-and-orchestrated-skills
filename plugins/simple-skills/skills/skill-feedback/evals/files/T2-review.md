# Review notes, run 2026-11-29-archive-export, task T2.1 (claims for permanent delete), attempt 3
Spec (written with claude-write-task, orchestration 0.6.2) said: "a chat claims run R when one of its
Bash commands contains `mkdir` and `runs/R`".
- internal/chats/claims.go:88 — `cat runs/v/x # mkdir` claims run v: the comment is parsed as a command.
- internal/chats/claims.go:91 — `mkdir /tmp/runs/v` claims workspace run v (absolute path outside the workspace).
- internal/chats/claims.go:120 — an unreadable sessions/ log is skipped, so other chats' claims are ignored (fails open).
Same class as attempts 1 and 2: over-claiming from parsed shell text.
