# Stage 3: Bruno collection (design)

Status: proposed, awaiting approval. Parent: [overall design](2026-11-11-branch-deployment-design.md) (row 3 and the 6b smoke step).

## Intent

A collection of API requests in the repo that (a) a developer or QA opens in the Bruno app to try an env by hand, and
(b) a command runs as tests against any deployed env and fails on a broken one (`bru run`). The same files serve both.
Later (stage 6b) CI runs it after a preview deploy as the smoke step. The user also wants to *learn* the practice: how to
keep one collection independent of the environment, run it as tests, and handle sensitive data.

## Goals / non-goals / anti-goals

- Goals: one collection, per-env `baseUrl`; every request has assertions, so `bru run` exits non-zero when something is wrong;
  JUnit output for CI; a worked example of a secret that never reaches git; docs for local use and for CI.
- Non-goals: wiring it into GitHub Actions (stage 5a/6b), authentication (the API has none), UI tests (Playwright, optional
  stage X), load tests, replacing the xUnit tests (those test the code in memory; this tests a *deployed* env as a black box).
- Anti-goals: URLs or secrets hardcoded in requests; tests that depend on the order of unrelated requests; write requests
  that would damage a shared env (we only ever point at disposable envs).

## Approaches considered

| | What | Trade-off |
|---|---|---|
| **A (picked)** | Bruno collection + CLI in `tests/bruno/`, assertions in the requests | files in git, GUI for QA, CLI for CI; JS only for small checks |
| B | A + the same checks again as Playwright API tests | duplicates the checks, two things to keep in sync |
| C | Playwright only | one test runner, but no GUI collection for QA and requests become code |

Playwright stays for UI end-to-end tests (optional stage X), not for API checks.

## Design

- **Location and format:** `tests/bruno/`, OpenCollection **YAML** (Bruno's default for new collections since v3.1; `.bru` and YAML
  cannot be mixed in one collection). Author's call.
- **CLI:** `@usebruno/cli` pinned in `tests/bruno/package.json` (devDependency, `npm ci` then `npx bru ...`), so no global install;
  Node is already on the machine. Author's call.
- **Environments:** `environments/dev.*` with `baseUrl = http://dev-api.localhost:8080`. A preview env gets **no file**: CI passes
  `--env dev --env-var baseUrl=<preview url>`. Local custom env: same flag. No URL appears in any request.
- **Requests** (folder per area; every one has `assert` and where useful a small `tests` block):
  health live/ready; `/features`; `GET /products` (the 5 seeded products, fixed ids from `Seed0001Products`); `GET /products/{id}`
  of a seeded id (name, price); unknown id -> 404; `POST /products` valid -> 201 + `Location`, then `GET` that location (the id
  and name are carried by a collection variable); `POST` invalid -> 400 with field errors; `GET /products/stats` -> 200 or 404
  depending on the flag (both accepted, flag state not assumed). Chaos is **not** in the collection (it would break the others).
- **Secret demo:** the collection reads `QA_TOKEN` from the process environment: the requests send header
  `X-QA-Token: {{process.env.QA_TOKEN}}` (the API ignores it today; a placeholder for the real credential of stage 6a) and one
  test asserts the value is present, so a run without it goes red and shows what a missing secret looks like. Locally the value
  comes from `tests/bruno/.env` (gitignored) created from the committed `.env.example`; in CI from the pipeline's secret store as an
  environment variable (or `--env-var`). A short table in the docs compares the three ways (`.env`, app "secret" variable which the CLI
  cannot see, CI secret) and says why the app's secret variables are not used for CLI runs. How the CLI actually picks the value up
  (file vs process env vs `--env-var`) is verified in the first step, not assumed.
- **Docs:** new section in `docs/development.md` (collection, run locally, secrets, the fresh-env rule), a pointer in
  `docs/environments.md`, README docs table, `docs/architecture.md` layout row, `docs/decisions.md`.
- **Tests of the tests:** a deliberately broken run is part of the check: wrong `baseUrl` and missing `QA_TOKEN` must fail with a
  non-zero exit code; mutation of one assertion must turn the run red.

## Constraints

- Never commit (CLAUDE.md); small steps with a stop after each for the user to try; STATUS and docs updated per step.
- No product code changes. The dev env (`./deploy/deploy.ps1 -Env dev`) must be running for the checks.
- `bru run` against a fresh env (seeded, not reset between runs): the POST request leaves a product behind, so assertions must
  not assume exactly five products after a run: they check "at least the five seeded ones by id".

## Left to the builder

File names and folder layout inside `tests/bruno/`, exact assertion expressions, the JUnit file location (git-ignored), the
exact env file shape of the pinned CLI version.
