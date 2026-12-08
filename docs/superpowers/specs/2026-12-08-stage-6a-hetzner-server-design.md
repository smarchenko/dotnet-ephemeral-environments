# Stage 6a: a Hetzner server that runs environments

Parent: [`2026-11-11-branch-deployment-design.md`](2026-11-11-branch-deployment-design.md). Decisions:
[`docs/decisions.md`](../../decisions.md).

## Intent

QA must reach preview environments, so they have to run on a server, not on the laptop. The user also wants to
see how all of it is configured (domain, DNS, certificates, firewall), so the configuration lives in the repo as
code, not behind a platform.

**Done when**, from the laptop:

1. `terraform apply` creates the server, firewall and the `*.preview` DNS record from nothing (the zone exists already).
2. An env deployed to the server opens at `https://<env>.preview.<domain>` and `https://<env>-api.preview.<domain>`
   with a valid certificate, asks for a password, and the widget works.
3. The Bruno collection passes against it, and `destroy.ps1` removes it.
4. From the internet only ports 22, 80 and 443 answer; dashboards are reached through an SSH tunnel.
5. Local deploys behave as before.

## Non-goals

- Deploying from GitHub on PR events, PR comments, post-deploy smoke in CI, flags from labels, a limit on the
  number of envs (all 6b).
- OAuth login (later, replaces the password middleware).
- Backups, high availability, monitoring alerts, remote Terraform state, a staging env, Kubernetes.

**Anti-goals:** a secret, token, password or server IP in the repo; a server configured by hand that `terraform
apply` cannot recreate; a second set of deploy scripts for the server.

## Approaches

How an env gets onto the server:

| Approach | Trade-off | |
|---|---|---|
| Build on the server over SSH | scripts barely change; .NET builds compete with running envs for a small VPS | rejected |
| **Build outside, push to ghcr.io, the server pulls** | standard, small server, visible which image runs; deploy needs a registry mode | **picked** |
| Off-the-shelf PaaS (Coolify) | PR previews built in; own DB/migrate/seed flow would need hooks, and hides the configuration | rejected |

Protecting previews (the widget calls the API from the browser, cross-origin, so a password on both hosts breaks it):

| Approach | Trade-off | |
|---|---|---|
| **Traefik Basic Auth everywhere, widget calls go to `<env>.…/_api`** | one shared password, no new component; previews do not exercise CORS | **picked** |
| Password on Web only | simplest; the API stays open to anyone who guesses the name | rejected |
| GitHub login (`oauth2-proxy`) | per-person access; another component, QA needs GitHub accounts, automation needs a bypass | later |

## Design

### Terraform (`infra/hetzner/`)

- `hcloud` provider, run from the laptop, local state; state and `*.tfvars` git-ignored.
- Two Hetzner projects, two tokens: **servers** (server, firewall, SSH key) and **DNS** (zone, records). Only the DNS
  token goes onto the server (for certificates), so a leak from the server cannot touch the server itself.
- Server: x86, shared vCPU, 4 GB RAM, EU location, current Ubuntu LTS. Type and location are variables.
- Firewall: inbound 22, 80, 443 only. SSH stays open to any address (GitHub runners in 6b have changing IPs),
  keys only.
- DNS: only the A record `*.preview` to the server. **The zone is created once by hand** (the user's decision): it
  belongs to the domain, not to this project, which may be destroyed freely. Other projects add their own records.
  Rejected: the zone in this Terraform (this project would own the whole domain); a separate repo for one resource.
- cloud-init: Docker from Docker's repository, user `deploy` in the `docker` group (root-equivalent, which is why
  its key is a secret of the highest value), no password or root SSH login, automatic security updates, container
  log rotation.

### Platform on the server

`deploy/platform/compose.yml` plus a server override file; no copy of the whole file.

- Traefik: 443 with a wildcard certificate `*.preview.<domain>` from Let's Encrypt (DNS challenge, provider
  `hetzner`, `HETZNER_API_TOKEN`), 80 redirects to 443, certificates kept in a volume. Set up against the
  Let's Encrypt staging server first (rate limits).
- Basic Auth middleware from `EE_BASIC_AUTH_USERS` (`user:hash`), applied to every env router; the header is not
  passed to the apps. Bruno's `X-QA-Token` is unaffected.
- Postgres admin password is a real secret, never the local default.
- Traefik dashboard, Aspire Dashboard, OTLP and Postgres stay bound to `127.0.0.1`: SSH tunnel only.
- Change from the parent spec: **no OTLP API key**. The OTLP port is not published, and every env on the network
  would be handed the key anyway.

### Envs on the server

Same `deploy/env/compose.yml`. What differs is configuration, with local defaults unchanged:

- image names carry a registry prefix (ghcr.io); tags stay the commit SHA;
- public URLs are `https` without a port (`Cors__AllowedOrigins`, `Api__PublicBaseUrl`);
- a route `<env>.…/_api` to the API (prefix stripped), and `Api__PublicBaseUrl` points there;
- the apps trust Traefik's forwarded headers, so they know they are on HTTPS (check Swagger "Try it out");
- `/chaos` and Swagger stay on, behind the password.

### Deploy to a remote server

The same scripts (`deploy`, `destroy`, `list`, `db-*`), pointed at the server by settings:

- **build and push run on the local engine, everything else on the remote one** (`DOCKER_HOST=ssh://…`). Today
  `DOCKER_HOST` sends the build to the remote too, which this must not do;
- readiness checks use the public HTTPS URL with the password;
- laptop settings (host, domain, registry, passwords) in a git-ignored file under `.ee/`, with a committed example.
  6b supplies the same values from GitHub Secrets/Variables.

### Checks

CI job for `infra/`: `terraform fmt -check`, `validate`, tflint, Trivy config scan; no cloud credentials. New
logic in the deploy module gets Pester tests.

## The user's own actions

Hetzner account, two projects and their tokens; the DNS zone; an SSH key; installing Terraform; running `terraform apply`
(this starts billing); setting Hetzner's nameservers at Porkbun; `docker login ghcr.io` with a token that can
write packages, and making the packages public once. Claude does not create accounts or spend money.

## Left to the builder

File names inside `infra/hetzner/`, variable names, how the module picks the engine per step, order of tasks.
