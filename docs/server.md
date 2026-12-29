# The preview server (Hetzner)

One long-lived server that runs environments, reachable from the internet (stage 6a,
[spec](superpowers/specs/2026-12-08-stage-6a-hetzner-server-design.md)). This page starts from zero.

> Done so far: the server and its DNS record (Terraform), the platform on it (Traefik with HTTPS and a password,
> PostgreSQL). Deploying environments to it comes next.

## What gets created

```
Porkbun (registrar): <domain> --nameservers--> Hetzner DNS

Hetzner project "smarlab-dns"       Hetzner project "ee-servers"
  DNS zone <domain>  (by hand)        server ee-preview (Ubuntu + Docker)
  *.preview.<domain> ---------------> firewall: only 22, 80, 443
                                      SSH key
```

Two projects, because a Hetzner API token works for its whole project: the server later needs a token to get
certificates, and that token must not be able to touch servers.

**The zone is not part of Terraform.** It belongs to the domain, not to this project: you create it once, by hand,
and every project adds its own records to it. Terraform here adds only `*.preview`; records of other things on the
domain (`kuku.<domain>`) are never touched.

Words used below: **SSH** is the encrypted remote terminal; a **key pair** is its password replacement (the private
file stays with you, the `.pub` file goes to the server). **Terraform** reads the files in `infra/hetzner/` and
creates exactly what they describe; it remembers what it created in a **state file**.

**Cost:** billed per hour from `terraform apply` until the server is destroyed (switching it off does not stop the
bill). The type used, `cx23`, was about €6 a month with its IPv4 in December 2026, before VAT; check the price in
the console. DNS zones are free.

## 1. Hetzner account and two tokens (once)

1. Register at <https://accounts.hetzner.com/signUp>, add a payment method. A new account may be asked to verify
   the identity; this can take a while.
2. Open <https://console.hetzner.com>. Create two projects: **New project** → `ee-servers`, then `smarlab-dns`.
3. In **each** project: **Security** (left menu) → **API tokens** → **Generate API token**, permission
   **Read & Write**. The token is shown **once**: keep both in a password manager, and do not mix them up.

Turn on two-factor authentication for the account.

## 2. The DNS zone and the nameservers (once per domain)

1. Console → project `smarlab-dns` → **DNS** → add a zone named `<domain>`, type **primary**. If it offers to import
   existing records, start empty (the registrar's parking records are not needed).
2. The zone shows its Hetzner nameservers.
3. At <https://porkbun.com>: **Domain Management** → your domain → **Details** → **Authoritative Nameservers** (edit):
   remove the four Porkbun ones, enter Hetzner's, one per line (without a trailing dot), save. Leave DNSSEC off.

The change takes from minutes to a few hours; carry on meanwhile. Check:

```powershell
nslookup -type=NS <domain> 1.1.1.1      # shows Hetzner's names
```

## 3. An SSH key for this server (once)

In PowerShell:

```powershell
ssh-keygen -t ed25519 -f "$HOME\.ssh\ee_server" -C ee-server
```

At `Enter passphrase` press Enter twice. A key without a passphrase is simpler here (Docker opens many SSH
connections); anyone who copies the file can log in, so it stays on this machine. Use this key for nothing else.

Result: `ee_server` (private: never share, never commit) and `ee_server.pub` (public).

## 4. Settings for Terraform (once)

Terraform is needed: `terraform version` (install: `choco install terraform` or
<https://developer.hashicorp.com/terraform/install>).

```powershell
cd infra/hetzner
Copy-Item terraform.tfvars.example terraform.tfvars
Get-Content "$HOME\.ssh\ee_server.pub"      # copy this whole line
notepad terraform.tfvars
```

Fill in `hcloud_token` (project `ee-servers`), `dns_token` (project `smarlab-dns`), `domain`, `ssh_public_key`.
`terraform.tfvars` is git-ignored; it holds your tokens in plain text.

## 5. Create

```powershell
terraform init     # downloads the Hetzner plugin
terraform plan     # shows what would be created, changes nothing: expect "Plan: 4 to add"
terraform apply    # shows the plan again, creates after you type: yes   (billing starts)
```

At the end it prints `server_ip` (`terraform output` shows it again). Check the record:

```powershell
nslookup anything.preview.<domain> 1.1.1.1    # shows the server's IP
```

| Error from `apply` | What to do |
|---|---|
| server type unavailable / `resource_unavailable` | in `terraform.tfvars` set `location = "fsn1"` or `"hel1"`; or another x86 4 GB type that the console offers under **Add server**, as `server_type` |
| image not found | `image = "ubuntu-24.04"` |
| `unauthorized` | wrong token, or the two are swapped |
| zone not found | create the zone first (step 2), in the project whose token is `dns_token`; `domain` must match its name |

`apply` can be run again after a fix; it creates only what is missing.

## 6. First login

Add to `C:\Users\<you>\.ssh\config` (create the file if missing, no extension):

```
Host ee-server
  HostName <server_ip>
  User deploy
  IdentityFile ~/.ssh/ee_server
  IdentitiesOnly yes
```

```powershell
ssh ee-server "cloud-init status --wait; docker version"
```

The first time answer `yes` to the question about the host's fingerprint. Expected: `status: done` and Docker's
client and server versions. The server installs Docker for 2–5 minutes after creation; `Permission denied` or
`Connection refused` during that time means: wait and retry.

If the status is `error`, read `ssh ee-server "grep -iE 'error|fail' /var/log/cloud-init-output.log"` (the user has no
`sudo`; to change the server, change `cloud-init.yaml` and recreate it, below).

## 7. Settings for the scripts (once)

The scripts need to know the server, the domain and the passwords. They live in `.ee/server.env` (git-ignored, only
on your machine):

```powershell
Copy-Item deploy/server.env.example .ee/server.env     # run from the repo root; create .ee first if it is missing
notepad .ee/server.env
```
Every line is explained in the file. What to put:

| Setting | Value |
|---|---|
| `EE_SERVER_HOST` | `ee-server` (the name from `~/.ssh/config`, step 6) |
| `EE_DOMAIN` | `preview.<your domain>` |
| `EE_REGISTRY` | `ghcr.io/<your GitHub user>/ee` (used when deploying environments) |
| `EE_BASIC_AUTH_USER` / `_PASSWORD` | the login every environment asks for. Invent a long password |
| `EE_PG_ADMIN_PASSWORD` | the password of the database server. Make a random one (below) |
| `EE_DNS_TOKEN` | the token of the DNS project `smarlab-dns` (the same one as `dns_token`) |
| `EE_ACME_EMAIL` | your email: Let's Encrypt writes there about the certificate |
| `EE_ACME_STAGING` | `true` the first time (see below) |

A random password (24 characters, copy the output into the file and into your password manager):

```powershell
[Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(18)).Replace('+','-').Replace('/','_')
```

The password for QA is **not stored on the server**: only its hash (a scrambled form that cannot be turned back).
The scripts need the password itself to check an environment after a deploy, so it also lives in this file.

## 8. Start the platform on the server

```powershell
./deploy/platform.ps1 up -Server
```
It starts Traefik (the web entrance with HTTPS), PostgreSQL and the telemetry dashboard on the server, and prints
what is where. With `EE_ACME_STAGING=true` Traefik asks Let's Encrypt's **test** server for the certificate first: no
rate limits, so a mistake costs nothing, but browsers do not trust it. When it works, set `EE_ACME_STAGING=false` and
run `./deploy/platform.ps1 up -Server -Recreate` (it also applies any other changed setting).

Check from the laptop (nothing is deployed yet, so only the entrance answers):

```powershell
curl.exe -sk -o NUL -w "%{http_code}`n" https://ping.preview.<domain>      # 401: asks for the password
curl.exe -sk -u "qa:<password>" -o NUL -w "%{http_code}`n" https://ping.preview.<domain>   # not 401: the password works
curl.exe -s -o NUL -w "%{http_code}`n" https://ping.preview.<domain>       # production certificate: no -k, 401 too
```
and that the inside of the server is closed:

```powershell
Test-NetConnection 162.55.181.126 -Port 8090     # TcpTestSucceeded : False  (the same for 13000, 5442, 4317)
```
The dashboards, Postgres and the Traefik API are reached through an SSH tunnel; `up -Server` prints the command.

**Open the dashboards** (they listen on the server's `127.0.0.1` only, so there is no access without the tunnel and no
password page: the SSH key is the login). In a separate PowerShell window, which stays open while you use them:
```powershell
ssh -N -L 28090:127.0.0.1:8090 -L 23000:127.0.0.1:13000 ee-server        # Ctrl+C closes the tunnel
```
| What | Address while the tunnel is open |
|---|---|
| Traefik (routers, services, middlewares) | <http://localhost:28090/dashboard/> (the trailing `/` matters) |
| Grafana (traces, logs, metrics of every env; see [grafana.md](grafana.md)) | <http://localhost:23000> |

`ee-server` is the `Host` block of your `~/.ssh/config` (section 6), not a certificate. Add `-L 25442:127.0.0.1:5442` for
Postgres, or use `db-connect.ps1 -Server`. The Traefik dashboard shows the QA password's hash: do not share screenshots of it.

## 9. Deploy an env to the server

The images are built on your machine and pushed to a registry (GitHub's `ghcr.io`); the server only pulls them.

**Once:**
1. A GitHub token to push packages: GitHub > Settings > Developer settings > Personal access tokens > Tokens (classic) >
   scope `write:packages`. Do not paste it anywhere but the next command:
   ```powershell
   docker login ghcr.io -u <your GitHub login>        # the token is the password
   ```
2. `EE_REGISTRY` in `.ee/server.env` is `ghcr.io/<your GitHub login in lowercase>/ee`.

**Deploy** (the code must be **committed**: the server gets what CI will get; uncommitted changes are ignored with a note):
```powershell
./deploy/deploy.ps1 -Server -Env demo
```
It builds `api`, `web`, `migrator` for linux/amd64, pushes them, the server pulls them, creates the database `ee_demo`,
migrates, seeds, starts the env and checks it through the public address. Open `https://demo.preview.<domain>`: the
browser asks for the password once (user `qa`), and the widget works (it calls the API as `/_api` of the same address).

If a push answers `403` on an attestation manifest: the script already builds without provenance/SBOM for that reason.

**If the pull fails** ("must be public"): GitHub creates the packages private. Make `ee/api`, `ee/web`,
`ee/migrator` public (GitHub > your profile > Packages > the package > Package settings > Change visibility) and run
the same command again: the images are already in the registry, nothing is built twice.

## 10. CI: deploy from GitHub

The workflow `.github/workflows/preview.yml` deploys with the same scripts: **Actions > preview > Run workflow** (branch,
`deploy` or `destroy`, optional env name). After that a push to the branch redeploys the env, and closing the PR
removes it. It needs a key, the server's address and the password as **secrets of a GitHub Environment**, set once.
Do every step yourself; **never paste a key, password or token into a chat** (the commands below ask for values
themselves, hidden). `<owner>/<repo>` is your repository, `<address>` the server's IP.

**1. A key only for CI** (separate from yours, so you can revoke it alone; it equals root on the server, treat it so). It has **no passphrase**: the runner cannot type one. Write `-N ""` exactly (with `'""'` PowerShell makes the two quote characters the passphrase; check: `ssh-keygen -y -P "" -f $HOME\.ssh\ee_ci` prints the public key):
```powershell
ssh-keygen -t ed25519 -f "$HOME\.ssh\ee_ci" -C ee-ci -N ""
```

**2. Let the server accept it** (the public half only):
```powershell
Get-Content "$HOME\.ssh\ee_ci.pub" | ssh ee-server "cat >> ~/.ssh/authorized_keys"
ssh -i "$HOME\.ssh\ee_ci" -o IdentitiesOnly=yes deploy@<address> echo ok      # prints: ok
```
Then keep a rebuilt server in step: put the same public line in `terraform.tfvars` as
`ci_ssh_public_keys = ["ssh-ed25519 AAAA... ee-ci"]` and run `terraform plan`: it must say **No changes** (a new key
never replaces the running server; `user_data` is ignored on purpose).

**3. The server's host key** (so the runner does not trust the first connection blindly). Take it from the server over the
connection you already trust, and compare it with what your laptop recorded the first time:
```powershell
ssh ee-server "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
ssh-keygen -l -F <address>
```
The `SHA256:...` of the first line must equal the `ED25519` line of the second. (`ssh-keyscan` from Windows fails with
`unsupported KEX method`, and `ssh-keygen -lf -` does not read a pipe there: that is why the key comes from the server.)

**4. Let the workflow push the images.** The packages were made with your personal token, so `GITHUB_TOKEN` may not
write to them yet. For each of `ee/api`, `ee/web`, `ee/migrator`: GitHub > your profile > Packages > the package >
**Package settings > Manage Actions access > Add repository** > this repository > role **Write**. They stay public.

**5. The Environment `preview` and its values** (it is created by the first command):
```powershell
gh api -X PUT repos/<owner>/<repo>/environments/preview
Get-Content -Raw "$HOME\.ssh\ee_ci" | gh secret set EE_SSH_KEY --env preview --repo <owner>/<repo>
gh secret set EE_SERVER_ADDRESS --env preview --repo <owner>/<repo>            # asks for the value: the server's IP
gh secret set EE_BASIC_AUTH_PASSWORD --env preview --repo <owner>/<repo>       # asks: the same password as in .ee/server.env
gh variable set EE_DOMAIN --env preview --repo <owner>/<repo> --body "preview.<your domain>"
gh variable set EE_BASIC_AUTH_USER --env preview --repo <owner>/<repo> --body qa
ssh ee-server "cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub" | gh variable set EE_SERVER_HOSTKEY --env preview --repo <owner>/<repo>
```
Check (names only, values stay hidden): `gh secret list --env preview --repo <owner>/<repo>` shows the three secrets,
`gh variable list --env preview --repo <owner>/<repo>` the three variables. Do **not** add required reviewers or a branch
restriction: any branch must be deployable, the protection is that only you can push and run workflows.

**Revoke the CI key** (leak or a new laptop): delete its line from `~/.ssh/authorized_keys` on the server, delete the
secret `EE_SSH_KEY`, make a new pair (steps 1, 2, 5). The workflow itself must be on `master` before the **Run workflow**
button appears.

## 11. Another developer on the server

Someone who should **see and manage** the envs from their own machine (`list`, `deploy -Server`, `destroy -Server`, a
tunnel to a database). Certificates are not needed: the browser trusts the Let's Encrypt one. **A login on the server
is root** (the user `deploy` is in the group `docker`): give it only to people you trust with every env and its data.
Someone who only needs to *look at an env* needs just its address and the QA password, nothing of this section.

**The newcomer, on their machine:**
1. Docker (Docker Desktop is fine) and PowerShell 7; clone the repository.
2. Their own key: `ssh-keygen -t ed25519 -f "$HOME\.ssh\ee_server" -C "<name>"` (passphrase welcome, this is a personal key).
   They send you the **`.pub`** file; the private one never leaves their machine.

**You, on the server:**
```powershell
"<the public key line they sent>" | ssh ee-server "cat >> ~/.ssh/authorized_keys"
```
A server built again from Terraform knows only the keys in `terraform.tfvars`. `ci_ssh_public_keys` is just a list of
extra authorised keys (the name says CI because it came first), so put their line there too, or they must be added
by hand once more after a rebuild.
Give them the QA password and the server address through a password manager, **not** a chat.

**The newcomer again** (sections 6 and 7, with their own key):
1. `~/.ssh/config` block `Host ee-server` as in [section 6](#6-first-login), their own `IdentityFile`. Check the host key
   the first time: ask you for the fingerprint (`ssh ee-server "ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"`
   on your side) and compare it with what ssh shows before answering `yes`.
2. `.ee/server.env` from `deploy/server.env.example` as in [section 7](#7-settings-for-the-scripts-once): the same
   `EE_DOMAIN`, `EE_REGISTRY`, user and password.
3. Check: `./deploy/list.ps1 -Server` lists the envs. `docker login ghcr.io` is needed only to *deploy from their machine*
   (a token with `write:packages`); deploying from GitHub needs none.
4. For **Run workflow** on GitHub they need write access to the repository. A second writer can read the Environment's
   secrets through a branch's code: turn on **required reviewers** for the Environment `preview` first (see
   [the risks](superpowers/specs/2026-12-09-stage-6b-preview-deploy-design.md#known-risks-accepted-for-a-one-owner-poc-from-the-security-review)).

**When they leave:** delete their line from `~/.ssh/authorized_keys` on the server (find it by the comment), remove them
from the repository, and rotate what they knew: the QA password (`EE_BASIC_AUTH_PASSWORD` in `.ee/server.env`, the
platform `up -Server -Recreate`, the Environment secret). The CI key stays unless they had it.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `curl` says `000` / connection failed, but the server answers with `--resolve <name>:443:<ip>` | **Stale DNS cache** (your router or provider still holds the registrar's old records, e.g. `pixie.porkbun.com`). Compare `nslookup <name>` with `nslookup <name> 1.1.1.1`. Wait for it to expire, restart the router, or set the PC's DNS to 1.1.1.1. Traefik itself is not affected (it asks 1.1.1.1) |
| `/acme/acme-*.json` stays 0 bytes, Traefik serves `TRAEFIK DEFAULT CERT` | no certificate was requested or it failed: `ssh ee-server docker logs ee-platform-traefik-1` (level INFO shows `Obtaining bundled SAN certificate` ... `Server responded with a certificate`). Wrong `EE_DNS_TOKEN` or zone name show up there as an error |
| The browser warns about the certificate | `EE_ACME_STAGING=true`: Let's Encrypt's test certificates. Set `false`, `./deploy/platform.ps1 up -Server -Recreate` |
| `Docker on the server is not reachable` | `ssh ee-server "echo ok"` first; then `docker version` over it |
| ssh asks for the key passphrase on every command | the key has a passphrase (ours has none). Load it once per session: `Get-Service ssh-agent \| Set-Service -StartupType Manual; Start-Service ssh-agent; ssh-add $HOME\.ssh\ee_server` (needs an elevated PowerShell for the service) |
| `Missing server settings` | the named keys are empty or missing in `.ee/server.env` |

The certificate is renewed by Traefik about a month before it expires (it lasts 90 days) while the platform runs.

## Day to day

- **The state file** `infra/hetzner/terraform.tfstate` exists only on your machine and is git-ignored. Keep a private
  copy after each `apply`; without it Terraform forgets what it created.
- **Changing `cloud-init.yaml`, the SSH key, the image or the location replaces the server** (`plan` says
  `must be replaced`): everything on it is lost, and the IP changes.
- **Stop paying:** `terraform destroy` removes everything this project created: server, firewall, key and the
  `*.preview` record. The zone and its other records stay. `terraform apply` brings it back with a new IP: update `~/.ssh/config`, and run
  `ssh-keygen -R <old ip>` if SSH complains about a changed host.

## Tests of the configuration

No account or token needed:

```powershell
terraform -chdir=infra/hetzner init -backend=false
terraform -chdir=infra/hetzner test
```
