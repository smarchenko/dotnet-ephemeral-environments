# Stage 5b, step 2: the Dockerfiles and the images they build

## Overview of changes

| Category | Change | Details |
|---|---|---|
| Contract | None | |
| Data | None | |
| Design | One script `tools/image-check.ps1` and one CI job `image-checks`: hadolint on the three Dockerfiles, a build of the three images, a Trivy scan of each ([alternatives](#alternatives)) | [Design](#design) |
| Security | A fixable HIGH or CRITICAL vulnerability in a built image, or a bad practice in a Dockerfile, fails a check before the preview deploys it; exceptions are written down with a reason and an expiry date | [Design](#design) |
| Compatibility | A PR can turn red without a code change of its own, when a new CVE appears in a base image; the way out is an exception in `.trivyignore.yaml` | [Exceptions](#4-exceptions) |
| Performance | One more CI job: three image builds and three scans on every PR (minutes; measured on the first run) | [CI job](#3-the-ci-job) |
| Dependencies | hadolint and Trivy as Docker images pinned by digest; no new packages or actions | [Tools](#1-the-script) |
| Tests | 10 Pester scenarios + the user's acceptance on GitHub | [Test plan](#test-plan) |

**Assumptions (not in the requirements):** see [Assumptions](#assumptions).

**Open questions:** 0.

## Task

Today nothing in the CI builds a Dockerfile or looks inside an image. The build, the analyzers, zizmor and CodeQL look at
code and workflows. The preview deploy is the first place where an image is built, and by then it is too late to learn that
a base image has a known vulnerability, or that a Dockerfile change does not even build (this is why a Dependabot PR for a
Docker image is green and proves nothing, see `development.md`).

Success:
- `./tools/image-check.ps1` runs locally and in CI, and builds the same three images the preview deploys (`Api`, `Web`, `DbTool`).
- A Dockerfile that breaks a hadolint rule of warning level or above fails the job.
- An image with a fixable HIGH or CRITICAL vulnerability fails the job; an unfixable one is only reported.
- A Dockerfile that does not build fails the job (this closes the "green proves nothing" gap for Docker updates, except for
  how the image behaves when it runs).
- Every exception is in the repository, with a reason and an expiry date.

Not done on purpose: a nightly or scheduled scan (no image of `master` runs anywhere for long, and every PR builds and scans
afresh), SARIF upload to the Security tab, VEX documents, Trivy secret or misconfiguration scanners on the images (secret
scanning with push protection is on in GitHub; Terraform is already checked by `infra-check.ps1`), the third-party images of
the platform (Traefik, Postgres, Aspire Dashboard in `deploy/`, we do not build them), making `image-checks` a required check
(the user does it after the first green runs), gitleaks (GitHub secret scanning with push protection replaces it).

## Measurements (2026-12-21, on `master`)

- hadolint 2.17.0 on the three Dockerfiles, default rules: no warning, no error. Info level only: `DL3066` in all three
  (`USER $APP_UID`, a numeric id kept in a variable on purpose, the .NET images define it), `DL3059` in `DbTool` (two `RUN`
  lines in a row, kept apart for the layer cache), `SC2086` in `Web` (`chown $APP_UID /keys`, unquoted, harmless).
- Trivy: **not measured** on the built images; the first run in the acceptance is the measurement. If a fixable HIGH or
  CRITICAL is found there, the way out is to rebuild on the newer base image, or an exception with a reason.
- `infra-check.ps1` already runs Trivy 0.77.0 from a Docker image pinned by digest, and `workflow-check.ps1` runs its tools
  the same way: this step follows that pattern.

## Design

### 1. The script

`tools/image-check.ps1` (PowerShell 7.2, like the other tools). Needs Docker and network (Trivy's vulnerability database).
Every tool runs from a Docker image pinned by tag and digest, **all steps always run** so one failure does not hide another:

1. **hadolint** on the three Dockerfiles in one run, with `.hadolint.yaml` at the repo root (`failure-threshold: warning`).
   Info-level findings are printed and do not fail. A finding that is wrong for one place is silenced in that Dockerfile with
   `# hadolint ignore=DLxxxx` and the reason on the line above.
2. **Build** of each image from the repo root, with the same Dockerfile and context the deploy uses
   (`docker build -f src/EphemeralEnvs.<Name>/Dockerfile -t ee-scan/<name>:ci .`), final stage only. A build that fails
   marks that image failed and the others still go on.
3. **Trivy** on every image that was built: `docker save` writes it to a temporary tar, and Trivy reads it with
   `image --input` inside its container. The Docker socket is **not** mounted into the Trivy container (a mounted socket
   gives the container control of the host's Docker). Flags: vulnerability scanner only, severities `HIGH,CRITICAL`,
   `--ignore-unfixed`, `--exit-code 1`, the exceptions file mounted read-only.
4. At the end: a list of what failed, an error annotation on GitHub per failing step (not the findings, which are in the
   log), exit code 1. Temporary files are removed in `finally`. The locally built `ee-scan/*` images are removed too.

The Trivy image is the one `infra-check.ps1` uses (same digest); a test checks that the two scripts do not drift apart.
The pinned digests are filled in on the day of the implementation, as in the other tools.

### 2. What is and is not scanned

The built (final) image: operating system packages and the .NET dependencies (`*.deps.json`) of the app inside it. Not the
build stage, not `deploy/` images. The preview deploy builds the same Dockerfiles, so what passes here is what gets deployed.

### 3. The CI job

`image-checks` in `ci.yml`, next to `infra-checks` and `workflow-checks`: runs on pull requests and on pushes to the main
branch, `permissions: contents: read`, checkout with `persist-credentials: false`, one step that runs the script. No secrets,
so it also runs on Dependabot's PRs: for a Docker base image bump this is the first check that really builds and scans it.
`image-checks` is not required when it appears; the user adds it to `protect-master` after the first green runs.

### 4. Exceptions

`.trivyignore.yaml` at the repo root, in Trivy's YAML format. Every entry has a `statement` (why this vulnerability does not
matter here: what calls it and why we do not) and an `expired_at` date; when the date passes, Trivy applies the entry no
more and the vulnerability fails the job again, so the reasoning is looked at once more. A test fails if an entry has no
statement or no date. The file does not exist at the start: no exception is needed until a scan asks for one.

An exception is a judgement, not a proof: "we do not use it" must say what in our code would have to call it.

### 5. Docs

`docs/development.md` (CI and pull requests: image checks, how to run them, how to add an exception, what to do when a PR
turns red because of a new CVE; Dependabot: a Docker PR is now built and scanned, only how the image behaves when it runs is
still not proved, so the preview run stays for it), `docs/environments.md` if the local run needs a note, `docs/decisions.md`,
`docs/STATUS.md`.

## Alternatives

| Option | Trade-off | Chosen | Becomes right when |
|---|---|---|---|
| One job on every PR, builds and scans always | Simplest; checks what the preview will really deploy; adds minutes to every PR | **Yes** | |
| The same job only when Dockerfiles, project files or packages change | Faster ordinary PRs; a PR without such a change still deploys a preview with a base image nobody scanned; a list of paths to maintain | No | the job takes so long that it hurts, and measured time says so |
| A + a nightly scan of `master` | Catches a CVE that appears between PRs; nothing of `master` runs for long here, and every PR scans afresh | No | an image of `master` runs permanently (a real production) |
| Trivy from its Docker image, fed by `docker save` | Same pattern as `infra-check.ps1`; one more step (the tar) | **Yes** | |
| Trivy with the Docker socket mounted | No tar; the scanner container controls the host's Docker | No | never in CI |
| `trivy-action` | Findings in the Security tab; a third-party action with the token | No | the findings in the Security tab are wanted (needs `security-events: write`) |
| hadolint failing from info level | Strictest; fails today on `DL3066` (intentional) and `DL3059` | No | the Dockerfiles get their own review round |
| hadolint failing from warning level | Fails on real mistakes, prints the rest | **Yes** | |
| Exceptions in `.trivyignore.yaml`, with reason and expiry | In the repo, reviewed, expire by themselves | **Yes** | |
| Plain `.trivyignore` | No reason, no expiry | No | |
| VEX documents | The standard way to say "not affected", for other people and tools | No | images are shipped to customers |

## Assumptions

- `HIGH` and `CRITICAL` with a fix available is the right bar (as in the roadmap); `MEDIUM` and unfixable ones are noise for
  a one-person PoC.
- A PR going red because of a fresh CVE in a base image, not because of its own change, is rare enough to settle with an
  exception or by waiting for the newer base image.
- The runner's Docker can build the three images in a reasonable time without a layer cache; if it cannot, the cache is added
  as a follow-up (measured on the first run).
- Trivy's vulnerability database can be downloaded from the runner on every run; if the download fails the job fails, it does
  not pass silently. A rate limit of the registry that serves it would be a reason to cache the database.
- The Dockerfiles stay on a tag of the base images (`sdk:10.0`, `aspnet:10.0`), so each build sees the latest patched image.
  Pinning them by digest is deferred hardening (STATUS).

## Test plan

Level: Pester in `tests/deploy/` (text checks on the files, and the script run with a fake `docker`, like the existing
`workflow-check.ps1` tests), plus the existing gates and the user's acceptance. New tests are written first and seen red.

| # | Scenario | Level |
|---|---|---|
| 1 | `image-check.ps1` pins the hadolint and Trivy images by digest, and its Trivy image is the one of `infra-check.ps1` | Pester |
| 2 | hadolint finds a problem, the build and Trivy are clean: exit 1, and the build and Trivy still ran | Pester (docker faked) |
| 3 | Trivy finds a vulnerability in one image, the others are clean: exit 1 and the failing image is named | Pester (docker faked) |
| 4 | One image does not build: exit 1, the image is named, the other two are still built and scanned | Pester (docker faked) |
| 5 | Everything clean: exit 0, no `ee-scan/*` image or temporary tar left | Pester (docker faked) |
| 6 | The Trivy call has `--ignore-unfixed`, severities `HIGH,CRITICAL`, `--exit-code 1`, reads `--input`, and no call mounts the Docker socket | Pester (docker faked) |
| 7 | `.hadolint.yaml` fails from `warning`; every entry of `.trivyignore.yaml` (if the file exists) has a `statement` and an `expired_at` | Pester |
| 8 | `ci.yml` has the job `image-checks` that runs the script, with `contents: read` and no secrets (the pins and `persist-credentials` tests cover it automatically) | Pester |
| 9 | The three Dockerfile paths in the script are the ones `deploy` builds the images from | Pester |
| 10 | The docs mention how to run the checks and how to add an exception | Pester |
| - | hadolint is clean on the real Dockerfiles and the three images build | `tools/image-check.ps1`, local and CI |
| - | Trivy on the real images: the result of the first run is written to the Decisions section | `tools/image-check.ps1`, local and CI |
| A | Acceptance: `image-checks` green on the PR and its duration noted; a throwaway PR with one `RUN apt-get install curl` in a Dockerfile turns it red (`DL3008`); a throwaway PR with an old base image (for example `aspnet:9.0.0`) turns the Trivy step red; `image-checks` added to `protect-master` | the user |

## Decisions during implementation

- Task 1, tools: hadolint `v2.17.0` `sha256:fcfb13bca1f605f3eb57d6afe57feb3451d1d4cbdfee1d3bdeeb3e7275b0f569` (`--version` says 2.17.0), Trivy the image of `infra-check.ps1`.
- Task 1, **`docker build --pull`** (not in the plan): without it a build reuses a base image that is already on the machine. The first real run
  used a 5 weeks old `aspnet:10.0` (.NET 10.0.15) and Trivy found fixable HIGH in all three images (4 in Debian packages, 8 in the .NET runtime, fixed in
  10.0.16). With `--pull`, as on a CI runner, the same run is clean. A test pins it (red, then green).
- Task 1, the first real run (2026-12-21, Windows, `--pull`): hadolint prints only the five info findings of the Measurements, the three images
  build, Trivy finds nothing fixable at HIGH or CRITICAL: **exit 0**. Trivy's `--severity HIGH,CRITICAL` must be quoted in PowerShell (an unquoted
  comma makes an array and two arguments): found by the flags test.
- Final review: Trivy 0.77.0 checked for real on `alpine:3.10` with a dummy `.trivyignore.yaml`: an entry with `statement` and a future `expired_at`
  removes the vulnerability from the report, the same entry with a past date brings it back. The format and `--ignorefile` work as designed.
- Final review: the check of the exceptions file also reports a list item that does not start with `id:` (it would escape the date check);
  the way the script hands the file to Trivy has a test.
- PR #55, first CI run: `image-checks` green, but 5 tests of `ImageCheck.Tests.ps1` red on the runner. On Linux `$context` was `$null` (an `if` that yields
  `@()` yields nothing), and splatting it handed the fake docker an empty first argument, so its anchored match missed `build`, `save` and `rmi`. The tests now run
  with `DOCKER_HOST` set (no `--context`, as on a runner), which reproduces it on Windows; the script builds `$context` and `$user` with `@(if ...)`.
