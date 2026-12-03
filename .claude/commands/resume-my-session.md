---
description: Restore context after a session restart and continue the current plan, respecting the stops
---

We have just restarted the session. Restore context first, then continue:

1. Read `docs/STATUS.md` to find the active stage/task, then its spec in `docs/superpowers/specs/` and its plan in `docs/superpowers/plans/`.
2. Read the plan's **ledger** `.superpowers/sdd/<plan-basename>/progress.md` (git-ignored): tasks with a `Task N: complete` line are done, `Ruling:` lines are decisions already taken. Trust the ledger and `git log` over your own recollection; never redo a completed task.
3. Run `git status` and `git log -n 5 --oneline`.
4. Reply in Ukrainian with a brief summary: what is done, what is uncommitted, and the exact next step of the plan.
5. Then decide:
   - If STATUS or the ledger says the last task is **awaiting the user's review/commit**, or there are uncommitted changes of a finished task: do **not** start the next task. Stop and wait for the user's go-ahead (CLAUDE.md: stop after each task).
   - If the next task is clear and nothing is waiting for the user, continue inline with `superpowers:executing-plans` (task-start, TDD, task-done), and stop after that task as CLAUDE.md requires.
   - If something is ambiguous or blocked, ask before touching code.

Additional instructions for this session: $ARGUMENTS
