# Branch-based deployment PoC

Sessions may restart abruptly. **On start, read `docs/STATUS.md`** — goal, current stage, next step, roadmap
status, deferred items. **Update it after every decision or completed step**: short, one or two lines, no log (git,
specs and plans hold the history). A new or changed decision that still holds goes to `docs/decisions.md`.

- Communicate with the user in Ukrainian.
- **Never commit.** The user reviews and commits. Leave changes in the working tree.
- Build the PoC in **small stages**; stop after each step for the user to try it.
- **After each step, report:** what was added, how it works, and a step-by-step guide to run and test it.
- **Keep `README.md` (short: quick start + links) and the matching `docs/*.md` up to date** with run instructions
  (every step that changes how to run/test updates them):
  `docs/environments.md` (envs and scripts: dev env, platform, deploy, db-*, demo data, checks, troubleshooting),
  `docs/development.md` (workflow, migrations, seed, IDE, tests, code quality), `docs/architecture.md` (layout, rules), `docs/resilience.md` (resilience experiments and lessons).
- Stack: .NET 10 (MVC Web + API), PostgreSQL, Docker (Linux engine: `DOCKER_CONTEXT=desktop-linux`);
  later CI (GitHub Actions / Azure DevOps) + Hetzner (Terraform) / Azure (Bicep), optional k8s.
- Specs: `docs/superpowers/specs/`, plans: `docs/superpowers/plans/`.
