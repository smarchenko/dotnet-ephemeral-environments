# Review checklist

The single checklist for reviewing a change: read by the AI review of a pull request
([ai-review.md](ai-review.md), `.github/workflows/ai-review.yml`, `.coderabbit.yaml`) and used for the author's final
review of a branch. Style, formatting and the rules of the analyzers are checked by the build
([development.md](development.md#code-quality)): do not comment on them.

Check only what the change touches. No theoretical threats: every finding comes with a concrete scenario. If there are no
findings, say so.

Finding format: `[blocking | should fix | note] file:line - description - scenario`

## Data

- **Transactions:** boundaries; what happens on an error halfway (partial writes); calls to external services inside a transaction.
- **Concurrency:** two users or two instances changing the same data, optimistic locking, race conditions; a background job started twice.
- **Idempotency:** what happens on a repeated delivery of a message or a repeated call.
- **Data access:** N+1, more data than needed, missing indexes for new queries, queries without a limit or paging.
- **Migrations:** compatibility with the previous version of the code while it is deployed, locking of big tables, rollback,
  migration of existing data.

## Security

- **Authorization:** does every new entry point (endpoint, handler, job) check the rights; is there a way round through another path.
- **Input validation:** bounds, formats, null, size.
- **Injection:** raw SQL, concatenation, commands, file paths.
- **Leaks:** personal or financial data in logs, errors and API responses; extra fields in DTOs.
- **Secrets** in code or configuration; **new packages:** known and maintained?

## What if

Only the questions the change touches, answered from the code (say what the answer rests on: "checked in the code",
"there is a test <name>", "assumption"; an assumption about something risky is a finding).

- **Data volume** (10x and 100x of the expected): a query without a limit, `ToList()` before a filter, a call to the database
  or HTTP inside a loop, everything in memory, an index for each new filter and sort.
- **A dependency is unavailable** (database, queue, external API): what the user sees; is there a retry policy and is it safe
  for this operation; a timeout and a `CancellationToken` on every external call.
- **An unstable connection:** a retry of a non-idempotent operation makes a duplicate; a break between a write and the
  publishing of an event; a break in the middle of a transaction; the answer did not arrive but the operation happened.
- **Existing data:** null, old formats, empty collections; very long strings, zero, negative values, rounding of money;
  time zones and the borders of a day or a month.
- **Deployment:** the old and the new version run at the same time on the same database; rollback; a setting missing in one environment.
- **Observability:** how we learn that it broke in production; enough context in the logs without personal data.

## Compliance with the spec

The spec of the branch is in `docs/superpowers/specs/` (its "Task" and "Test plan").

- Is every scenario of the test plan implemented and tested.
- Deviations from the spec that are not written under "Decisions during implementation".
