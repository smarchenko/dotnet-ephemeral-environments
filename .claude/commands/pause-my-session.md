---
description: Hand off before ending the session: update docs/STATUS.md and the plan ledger
---

We are wrapping up this session. Prepare a clean handoff so the next session can resume seamlessly:

1. Run `git status` and `git diff --stat`. If work is uncommitted, say so (the user reviews and commits; never commit).
2. Update the **plan ledger** `.superpowers/sdd/<plan-basename>/progress.md` of the active plan (git-ignored, the executor's memory): make sure every finished task has its `Task N: complete` line, every decision has its `Ruling:` line, and add one line for the step currently in progress if a task is half done.
3. Update `docs/STATUS.md` per CLAUDE.md: **short, one or two lines, no log**. Only:
   - the active stage/task with links to its spec (`docs/superpowers/specs/`) and plan (`docs/superpowers/plans/`) and the ledger directory;
   - whether work is waiting for the user's review/commit;
   - the exact next step and any open question or blocker.
   A decision that still holds goes to `docs/decisions.md`, not STATUS. Do not edit the plan's checkboxes.
4. Reply in Ukrainian with a brief confirmation of what was updated and what the next session will do first.

Additional notes to include in the handoff: $ARGUMENTS
