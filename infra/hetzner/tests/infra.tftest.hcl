# What the server must look like. Mock providers: no account, no token, nothing is created.
# Run: terraform -chdir=infra/hetzner init -backend=false; terraform -chdir=infra/hetzner test

mock_provider "hcloud" {
  mock_resource "hcloud_ssh_key" {
    defaults = { id = "1" }
  }
  mock_resource "hcloud_firewall" {
    defaults = { id = "2" }
  }
  mock_resource "hcloud_server" {
    defaults = { id = "3", ipv4_address = "203.0.113.10" }
  }
}

mock_provider "hcloud" {
  alias = "dns"
}

variables {
  hcloud_token   = "servers-token-for-test"
  dns_token      = "dns-token-for-test"
  domain         = "example.test"
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestkey ee-test"
}

run "only_ssh_and_web_ports_are_open" {
  assert {
    condition     = toset([for r in hcloud_firewall.web.rule : r.port]) == toset(["22", "80", "443"])
    error_message = "The firewall must open exactly 22, 80 and 443."
  }
  assert {
    condition = length(hcloud_firewall.web.rule) == 3 && alltrue([
      for r in hcloud_firewall.web.rule : r.direction == "in" && r.protocol == "tcp"
    ])
    error_message = "Only three inbound TCP rules."
  }
}

run "preview_names_point_to_the_server" {
  assert {
    condition     = hcloud_zone_rrset.preview_wildcard.zone == "example.test"
    error_message = "The record goes into the domain's zone, which exists already."
  }
  assert {
    condition     = hcloud_zone_rrset.preview_wildcard.name == "*.preview" && hcloud_zone_rrset.preview_wildcard.type == "A"
    error_message = "Expected an A record *.preview."
  }
  assert {
    condition     = one(hcloud_zone_rrset.preview_wildcard.records).value == hcloud_server.preview.ipv4_address
    error_message = "*.preview must resolve to the server."
  }
}

run "the_server_is_closed_to_passwords_and_holds_no_token" {
  assert {
    condition     = strcontains(local.cloud_init, "PasswordAuthentication no") && strcontains(local.cloud_init, "PermitRootLogin no")
    error_message = "No password and no root login over SSH."
  }
  assert {
    condition     = strcontains(local.cloud_init, var.ssh_public_key)
    error_message = "The deploy user gets the public key."
  }
  assert {
    condition     = !strcontains(local.cloud_init, "servers-token-for-test") && !strcontains(local.cloud_init, "dns-token-for-test")
    error_message = "No Hetzner token in cloud-init."
  }
  assert {
    condition     = can(yamldecode(local.cloud_init).users[0].name) && yamldecode(local.cloud_init).users[0].name == "deploy"
    error_message = "cloud-init must be valid YAML that creates the user deploy."
  }
}

run "rejects_a_private_key_instead_of_the_public_one" {
  command = plan

  variables {
    ssh_public_key = "-----BEGIN OPENSSH PRIVATE KEY-----"
  }

  expect_failures = [var.ssh_public_key]
}
