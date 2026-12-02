# Stage 3: Bruno collection Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Bruno collection in `tests/bruno/` that QA opens in the app and `bru run` runs as tests against any deployed env, with a worked example of a secret kept out of git.

**Architecture:** Collection of YAML requests, each with assertions; one committed environment `dev` that only sets `baseUrl`; the CLI (`@usebruno/cli`, pinned in `tests/bruno/package.json`) runs it, with `--env-var baseUrl=...` for any other env. The secret `QA_TOKEN` is read from the process environment (`.env` locally, CI secret store in CI).

**Tech Stack:** Bruno (OpenCollection YAML, v3.1+ format), `@usebruno/cli` via npm (Node 24 is installed), PowerShell, the running `dev` env.

**Spec:** `docs/superpowers/specs/2026-12-02-stage-3-bruno-design.md`

## Global Constraints

- Never commit (CLAUDE.md). Stop after each task for the user to try it; report what was added, how it works, and a run-and-test guide in Ukrainian (the user reads Ukrainian; code, files and docs in English).
- After every task: update `docs/STATUS.md` (one or two lines); docs of a task are part of that task (`docs/development.md`, README, `docs/environments.md`, `docs/architecture.md`, `docs/decisions.md` as listed per task).
- YAML collection format only (`.bru` and YAML cannot be mixed). CLI pinned in `tests/bruno/package.json`; no global install.
- No URL and no secret hardcoded in a request. `baseUrl` comes from the environment or `--env-var`.
- No product code changes. The `dev` env (`./deploy/deploy.ps1 -Env dev`) must be running; API at `http://dev-api.localhost:8080`. In PowerShell the checks use `curl.exe` (Invoke-RestMethod does not resolve `*.localhost`).
- Seeded ids (`Seed0001Products`): Notebook A5 `0196a000-0000-7000-8000-000000000001` (4.50), Ballpoint pen `...0002` (1.20), Desk lamp `...0003` (34.99), USB-C cable 1 m `...0004` (9.90), Coffee mug `...0005` (12.00).
- A run must be repeatable: the POST request leaves a product behind, so no assertion assumes exactly five products.

## Review Focus

1. A run **without `QA_TOKEN`** must go red with a message that names the variable (not a silent pass). Pinned: Task 3.
2. A run against a **wrong or unreachable `baseUrl`** must exit non-zero (not "0 requests, passed"). Pinned: Task 1.
3. **Two runs in a row** against the same env both pass (POST leftovers, carried ids). Pinned: Task 2.
4. `GET /products/stats` passes with the flag **on and off** (`deploy -Flags ProductStats`). Pinned: Task 2.
5. **The secret does not leak:** `.env` and the reports are git-ignored; the CLI's console output and JUnit file do not print the token value. Pinned: Task 3.

---

### Task 1: Collection skeleton, CLI, health and features

**Files:**
- Create: `tests/bruno/package.json` (devDependency `@usebruno/cli`, exact version; script `"test": "bru run --env dev"`), `tests/bruno/package-lock.json`, the collection root file and `environments/dev` per the YAML structure reference (https://docs.usebruno.com/opencollection-yaml/structure-reference), `tests/bruno/health/*` (live, ready), `tests/bruno/features/get-features`, `tests/bruno/.gitignore` (`node_modules/`, `.env`, `results*.xml`)
- Modify: `docs/STATUS.md`

**Interfaces:**
- Produces: environment variable `baseUrl` (dev = `http://dev-api.localhost:8080`); every later request uses `{{baseUrl}}`; the folder layout `tests/bruno/<area>/<request>`; `npm test` in `tests/bruno` as the run command.

- [ ] **Step 1: Install the CLI** pinned: `npm install --save-dev --save-exact @usebruno/cli` in `tests/bruno`; record the version. Then `npx bru --version`.
- [ ] **Step 2: Write the requests with assertions** (no run yet): `GET {{baseUrl}}/health/live` and `/health/ready` -> status 200, body `Healthy`; `GET {{baseUrl}}/features` -> 200, JSON has boolean `productStats`.
- [ ] **Step 3: Run RED first**, with an assertion deliberately wrong (e.g. status 201): `npm test` in `tests/bruno` against the running `dev` env. Expected: a failed assertion is reported and the exit code is non-zero (`$LASTEXITCODE`).
- [ ] **Step 4: Fix the assertion, run again.** Expected: all green, exit code 0.
- [ ] **Step 5: Wrong baseUrl:** `npx bru run --env dev --env-var baseUrl=http://nope.localhost:8080` -> failures and a non-zero exit code (Review Focus 2). If the CLI exits 0 on connection errors, record a ruling and make the run fail another way (assertion on response presence).
- [ ] **Step 6: Open the collection in the Bruno app** (Open Collection -> `tests/bruno`), pick env `dev`, send a request. Expected: it works the same way.
- [ ] **Step 7: Docs:** `docs/development.md` new section "API tests with Bruno" (open in the app, `npm ci` + `npm test`, `--env-var baseUrl=...` for another env); README docs table mentions it; `docs/environments.md` gets a pointer ("check an env with the Bruno collection"); `docs/architecture.md` layout row for `tests/bruno`. STATUS, stop and report.

### Task 2: Product requests

**Files:**
- Create: `tests/bruno/products/` requests: `list`, `get-seeded`, `get-unknown`, `create-valid`, `get-created`, `create-invalid`, `stats`
- Modify: `docs/STATUS.md`

**Interfaces:**
- Consumes: `{{baseUrl}}` (Task 1).
- Produces: collection variable `createdId` set by `create-valid` (from the `Location` header) and read by `get-created`; requests run in the order of their `seq` numbers.

- [ ] **Step 1: Write the requests with assertions:**
  - `list`: 200; the response contains the five seeded ids with their names and prices (at least five items).
  - `get-seeded`: id `...0001` -> 200, `name` "Notebook A5", `price` 4.5.
  - `get-unknown`: a valid unused GUID -> 404; a non-GUID path (`/products/abc`) -> 404.
  - `create-valid`: `POST` `{"name":"Bruno smoke <random suffix>","price":1.5}` -> 201, `Location` matches `/products/<guid>`; a post-response script stores the id in `createdId`.
  - `get-created`: `GET /products/{{createdId}}` -> 200, same name and price.
  - `create-invalid`: `{"name":"  ","price":0}` -> 400 with field errors for `name` and `price`.
  - `stats`: 200 with `count`, or 404 (flag off); both accepted; if 200, `count >= 5`.
- [ ] **Step 2: Run RED:** `npm test` before `create-valid` stores the id (temporarily comment the script). Expected: `get-created` fails. Restore the script.
- [ ] **Step 3: Run GREEN:** `npm test`. Expected: all green.
- [ ] **Step 4: Run twice in a row** (Review Focus 3): both pass. Then flag both ways (Review Focus 4): `./deploy/deploy.ps1 -Env dev -Flags Api:ProductStats` then `npm test`, then `./deploy/deploy.ps1 -Env dev` then `npm test`; both green. (Flag syntax as in `docs/environments.md#feature-flags`.)
- [ ] **Step 5: Mutation check:** change one expected value (a price) and see the run go red; restore it.
- [ ] **Step 6: Docs:** the request list and the "fresh env" rule in the `development.md` section (POST leaves a product behind; never point write requests at a shared env). STATUS, stop and report.

### Task 3: The secret example

**Files:**
- Create: `tests/bruno/.env.example` (`QA_TOKEN=`), `tests/bruno/auth/qa-token-present` (request + test)
- Modify: collection-level headers (header `X-QA-Token: {{process.env.QA_TOKEN}}` on all requests), `tests/bruno/.gitignore` (already has `.env`), `docs/development.md`, `docs/decisions.md`, `docs/STATUS.md`

**Interfaces:**
- Consumes: the collection of Tasks 1-2.
- Produces: required process variable `QA_TOKEN`; the test `qa-token-present` fails with a message naming `QA_TOKEN` when it is empty or missing.

- [ ] **Step 1: Find out how the pinned CLI reads the value** before writing anything: try, in this order, (a) a `.env` file next to the collection root, (b) a real process environment variable, (c) `--env-var QA_TOKEN=...` (reachable as `{{QA_TOKEN}}` rather than `process.env`). Write down which of the three work in the CLI and in the app; this decides the final docs. If `{{process.env.QA_TOKEN}}` does not work in a header in the CLI, record a ruling and use the working form.
- [ ] **Step 2: Write the test first:** request `GET {{baseUrl}}/health/live` with the header; a test asserts the resolved header value is a non-empty string and, if empty, throws an error whose message contains `QA_TOKEN`.
- [ ] **Step 3: Run RED:** no `.env`, no variable: `npm test`. Expected: only `qa-token-present` fails (Review Focus 1), message names `QA_TOKEN`, exit code non-zero.
- [ ] **Step 4: GREEN locally:** copy `.env.example` to `.env`, set a fake value (`QA_TOKEN=local-demo-not-a-secret`), `npm test`. Expected: green. Then the CI form: no `.env`, `$env:QA_TOKEN='ci-demo'; npm test` (and/or `--env-var`, per Step 1). Expected: green.
- [ ] **Step 5: Leak check** (Review Focus 5): `git check-ignore tests/bruno/.env` prints the path; run with `--reporter-junit results.xml` and search the console output and `results.xml` for the token value: it must not appear (if the CLI prints headers, record a ruling and what the docs say about it). `git status` shows neither `.env` nor `results.xml`.
- [ ] **Step 6: Docs:** `development.md`: table of the three ways to hold a secret (`.env`, the app's "secret" variable which the CLI cannot see, a CI secret as an environment variable), why we use the first and third, how a pipeline passes it (a generic snippet, not wired); `decisions.md`: Bruno decisions (YAML, pinned CLI, no env file per preview, secrets via process environment). STATUS: stage 3 Done after the user's commit; stop and report.
