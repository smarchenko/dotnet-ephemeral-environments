# Stage 5b, step 2: the Dockerfiles and the images they build. Implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One script and one CI job lint the three Dockerfiles with hadolint, build the three images, and scan each with Trivy; a Dockerfile warning, a build failure or a fixable HIGH/CRITICAL vulnerability fails the job.

**Architecture:** `tools/image-check.ps1` follows `workflow-check.ps1` and `infra-check.ps1`: every tool is a Docker image pinned by digest, all steps always run, a list of what failed at the end. Trivy reads a tar made by `docker save` (no Docker socket in the container). Exceptions live in `.trivyignore.yaml`, hadolint's level in `.hadolint.yaml`. Pester tests run the script in a child `pwsh` with a fake `docker` function.

**Tech Stack:** PowerShell 7.2, Docker, hadolint 2.17.x, Trivy 0.77.0, GitHub Actions, Pester 6.2.0.

**Spec:** `docs/superpowers/specs/2026-12-21-stage-5b-2-image-scans-design.md`

## Global Constraints

- **Never commit.** Stop after each task and report in Ukrainian: what was added, how it works, how to run and test it, and a commit message. The user commits.
- Images pinned by tag and `@sha256:` digest. Trivy: exactly the image of `tools/infra-check.ps1` (`aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36`). hadolint: the release tag `v2.17.0` and its digest, read with `docker image inspect <image> --format '{{index .RepoDigests 0}}'`; check that `hadolint --version` of the pinned image says 2.17.0.
- Trivy flags: vulnerability scanner only, severities `HIGH,CRITICAL`, `--ignore-unfixed`, `--exit-code 1`; the image comes from `--input`, **no mount of the Docker socket**.
- hadolint fails from `warning` (`failure-threshold: warning`); info is printed only.
- Image tags built by the script: `ee-scan/api:ci`, `ee-scan/web:ci`, `ee-scan/migrator:ci` (the keys of `$script:EnvImages` in `deploy/lib/EphemeralEnvs.Deploy.psm1`), from the repo root, final stage only.
- On Windows the Linux engine: `--context desktop-linux` unless `DOCKER_HOST` is set (as the other tools do).
- No assertion of an existing test is changed or weakened; report every edited existing test file. Do not change a Dockerfile in this step.
- LF line endings. English in code, comments and docs. PowerShell passes `./tools/script-analysis.ps1`.

## Review Focus

1. One image that does not build must not hide the others, and a failed docker call (exit 125, not a finding) must read as a failed step, never as "clean" (Task 1, tests 3 and 4).
2. Leftovers: the temp folder with the tars and the `ee-scan/*` images are removed also when a step fails (Task 1, test 5 and a failing-run variant).
3. A hadolint finding must not stop the build and the scans, and the reverse (Task 1, test 2).
4. An exception without a reason or an expiry date silently turns into a permanent hole (Task 2, test 7).
5. The script's Dockerfile list drifting from what `deploy` builds, so the CI scans something the preview does not run (Task 1, test 9).

---

### Task 1: `tools/image-check.ps1` and its tests

**Files:**
- Create: `tools/image-check.ps1`, `.hadolint.yaml`, `tests/deploy/ImageCheck.Tests.ps1`
- Test: `tests/deploy/ImageCheck.Tests.ps1`

**Interfaces:**
- Produces: the script `./tools/image-check.ps1` (no parameters), exit code 0 or 1; on GitHub an `::error title=Images::...` line per failed step. Task 2's CI job runs it; Task 3's docs describe it.
- Produces: `.hadolint.yaml` at the repo root containing `failure-threshold: warning`.

- [ ] **Step 1: Write the failing tests** in `tests/deploy/ImageCheck.Tests.ps1`, modelled on `tests/deploy/WorkflowCheck.Tests.ps1`. A helper `Invoke-Check -Hadolint <int> -Build <hashtable> -Trivy <hashtable>` writes a wrapper that defines a fake `function docker`, sets `TEMP`/`TMPDIR` to a folder under `$TestDrive`, runs the script in a child `pwsh`, and returns `ExitCode`, `Calls` (what the fake recorded, in order) and `Leftovers` (files left in that temp folder). The fake tells the calls apart by their arguments: a `run` of the hadolint image, a `build` with `-t ee-scan/<name>:ci`, a `save` (it creates the file named after `-o`), a `run` of the Trivy image with `--input /scan/<name>.tar`, an image removal (`rmi`). Exit codes come from the hashtables (name to code, default 0). Tests (names are the contract):
  - `pins the hadolint and Trivy images by digest` and `uses the Trivy image of infra-check.ps1`: both scripts' text has the same `aquasec/trivy:<ver>@sha256:<64 hex>`; hadolint matches `hadolint/hadolint:v?\d+\.\d+\.\d+@sha256:[0-9a-f]{64}`.
  - `passes when everything is clean`: exit 0; calls contain one hadolint run, three builds, three saves, three Trivy runs; `Leftovers` is empty; every built tag has a matching `rmi`.
  - `fails when hadolint finds a problem, and still builds and scans` (hadolint exit 1): exit 1, three builds and three Trivy runs happened.
  - `fails when Trivy finds a vulnerability in one image and names it` (web exit 1): exit 1, the output names `web`, the other two Trivy runs happened.
  - `fails when one image does not build, and still builds and scans the others` (migrator build exit 1): exit 1, output names `migrator`, `api` and `web` were built and scanned, no Trivy run for `migrator`.
  - `fails when docker could not run a tool` (Trivy exit 125 for one image): exit 1.
  - `cleans up also when a step fails`: with a Trivy failure, `Leftovers` is empty and the `rmi` calls are there.
  - `scans with the agreed flags`: every Trivy run has `--scanners vuln`, `--severity HIGH,CRITICAL`, `--ignore-unfixed`, `--exit-code 1`, `--input`; no recorded call contains `docker.sock`.
  - `builds the Dockerfiles that deploy builds`: the set of `src/EphemeralEnvs.<Name>/Dockerfile` paths in `tools/image-check.ps1` equals the set in `$script:EnvImages` of `deploy/lib/EphemeralEnvs.Deploy.psm1` (both read as text).
  - `.hadolint.yaml fails from warning`: the file has `failure-threshold: warning`.

- [ ] **Step 2: Run the tests and see them fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/ImageCheck.Tests.ps1 -Output Detailed"`
Expected: every test FAILS (the script and the config do not exist).

- [ ] **Step 3: Create `.hadolint.yaml`** with `failure-threshold: warning` and a one-line comment that info-level findings are printed, not failing.

- [ ] **Step 4: Implement `tools/image-check.ps1`** (`#Requires -Version 7.2`, comment-based help like `workflow-check.ps1`, `$ErrorActionPreference = 'Stop'`, `$PSNativeCommandUseErrorActionPreference = $false`). Structure, in this order, all steps always running:
  1. Constants: the two pinned images (see Global Constraints), the `$images` list `api`, `web`, `migrator` with their Dockerfile paths, `$context` and `$user` as in `workflow-check.ps1`.
  2. A temp work folder under `[IO.Path]::GetTempPath()` for the tars, removed in `finally` together with the `ee-scan/*:ci` images (`docker rmi`, errors ignored).
  3. hadolint: one `docker run --rm` of the pinned image with the repo root mounted read-only at `/repo` as the working directory, running `hadolint` on the three Dockerfile paths (it reads `.hadolint.yaml` from the working directory).
  4. For each image: `docker build -f <Dockerfile> -t ee-scan/<name>:ci <repo root>`; if it fails, record `build <name>` and go on to the next.
  5. For each built image: `docker save -o <work>/<name>.tar ee-scan/<name>:ci`, then `docker run --rm` of the Trivy image with the work folder mounted read-only at `/scan`, `image --input /scan/<name>.tar` and the flags of Global Constraints; if `.trivyignore.yaml` exists in the repo root it is copied into the work folder and passed with `--ignorefile`. A failed `save` counts as a failed `trivy <name>`.
  6. At the end: for each failure an `::error title=Images::<step> failed (see the log of this job)` line on GitHub and `FAILED: <step>` in red; exit 1 if any; otherwise `Image checks passed.` in green.

- [ ] **Step 5: Run the tests and see them pass**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/ImageCheck.Tests.ps1 -Output Detailed"`
Expected: all PASS.

- [ ] **Step 6: Run the script for real** (Docker Desktop running): `./tools/image-check.ps1`
Expected: hadolint prints the three info findings of the spec and does not fail; the three images build; Trivy prints its result per image. **Write the Trivy result (clean, or the vulnerabilities found) into the spec's "Decisions during implementation"**. If a fixable HIGH or CRITICAL is found, stop and report it to the user with the options (a newer base image, or an exception) before going on.

- [ ] **Step 7: Run `./tools/script-tests.ps1` and `./tools/script-analysis.ps1`** (the second may need PSScriptAnalyzer ≥ 1.25.0; if it is not installed here, say so in the report). Expected: green, apart from a missing analyzer module.

- [ ] **Step 8: Report to the user** (Ukrainian, with a commit message) and stop.

---

### Task 2: Exceptions file test and the CI job

**Files:**
- Create: `tests/deploy/ImageChecksWorkflow.Tests.ps1`
- Modify: `.github/workflows/ci.yml`
- Test: the new file above (the existing `WorkflowPins.Tests.ps1` covers pins and `persist-credentials` of the new job automatically)

**Interfaces:**
- Consumes: `./tools/image-check.ps1` from Task 1.
- Produces: the job `image-checks` in `ci.yml`.

- [ ] **Step 1: Write the failing tests** in `tests/deploy/ImageChecksWorkflow.Tests.ps1` (text checks, style of `PreviewWorkflow.Tests.ps1`):
  - `ci.yml has the job image-checks that runs tools/image-check.ps1`: the job exists, its step runs `./tools/image-check.ps1` with `shell: pwsh`.
  - `image-checks needs no secrets and no more than read access`: the job block has no `secrets.` and no `permissions:` stronger than the file's `contents: read`.
  - `every exception in .trivyignore.yaml has a statement and an expiry date`: if the file exists, every list entry under its vulnerabilities key has a non-empty `statement` and an `expired_at` that parses as a date; if it does not exist, the test passes (use `-Skip`-free logic: assert on an empty entry list). Include a fixture check that proves the parser notices a missing field (an inline sample text with one bad entry makes the helper return it).

- [ ] **Step 2: Run the tests and see them fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/ImageChecksWorkflow.Tests.ps1 -Output Detailed"`
Expected: the two job tests FAIL; the exceptions test passes only for the fixture.

- [ ] **Step 3: Add the job `image-checks` to `.github/workflows/ci.yml`** next to `infra-checks` and `workflow-checks`, in their style: `runs-on: ubuntu-latest`, `timeout-minutes: 20`, the checkout with the same pinned SHA and `persist-credentials: false`, one step named `Dockerfiles and images` running `./tools/image-check.ps1`. A comment above the job: what it does, that it is not required yet, that it also runs on Dependabot PRs (no secrets).

- [ ] **Step 4: Run the new tests, then `tools/workflow-check.ps1` and `tests/deploy/WorkflowPins.Tests.ps1`**
Expected: all PASS, actionlint and zizmor clean.

- [ ] **Step 5: Report to the user** (Ukrainian, with a commit message) and stop. Note in the report: the job's duration and the real Trivy result come from the first run on GitHub.

---

### Task 3: Docs, decisions, status

**Files:**
- Modify: `docs/development.md`, `docs/decisions.md`, `docs/STATUS.md`, the spec ("Decisions during implementation"), `README.md` only if its list of checks names the CI jobs
- Create: `tests/deploy/ImageChecksDocs.Tests.ps1`

**Interfaces:**
- Consumes: the names and behaviour of Tasks 1 and 2.

- [ ] **Step 1: Write the failing test** `tests/deploy/ImageChecksDocs.Tests.ps1`: `development.md` mentions `tools/image-check.ps1`, `image-checks`, `.trivyignore.yaml` and `expired_at`.

- [ ] **Step 2: Run it and see it fail**

Run: `pwsh -NoProfile -Command "Invoke-Pester tests/deploy/ImageChecksDocs.Tests.ps1 -Output Detailed"`
Expected: FAIL.

- [ ] **Step 3: Update `docs/development.md`**: a section "Image checks" next to "Workflow checks" (what the job does, `./tools/image-check.ps1` and its needs, how to read a hadolint or Trivy finding, how to silence one: `# hadolint ignore=DLxxxx` with a reason, or an entry of `.trivyignore.yaml` with `statement` and `expired_at`, and that "we do not use it" must say what in our code would have to call it, what to do when a PR turns red because of a new CVE in a base image: wait for the newer base image or add an exception). In the Dependabot section change the Docker line: the image is now built and scanned by `image-checks`, only how it behaves when it runs is not proved, so the preview run stays. List `image-checks` among the CI jobs and say that it is not required until the user adds it to `protect-master`.
- [ ] **Step 4: `docs/decisions.md`**: decisions of the spec that still hold (the Trivy input by `docker save`, warning level, no nightly scan, exceptions with an expiry). **`docs/STATUS.md`**: 5b-2 implemented, awaiting the user's PR and acceptance. Fill the spec's "Decisions during implementation" (digests used, the first Trivy result from Task 1).
- [ ] **Step 5: Run the docs test, then the whole `./tools/script-tests.ps1`**
Expected: all PASS.
- [ ] **Step 6: Report to the user** (Ukrainian, with a commit message): the acceptance steps from the spec (green job and its duration, the two throwaway PRs, `image-checks` into `protect-master`). Stop.
