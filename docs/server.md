# The preview server (Hetzner)

One long-lived server that runs environments, reachable from the internet (stage 6a,
[spec](superpowers/specs/2026-12-08-stage-6a-hetzner-server-design.md)). This page starts from zero.

> Done so far: **creating the server and its DNS record** with Terraform. Deploying environments to it comes next.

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
