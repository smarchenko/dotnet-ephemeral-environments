# The one long-lived server that runs the preview environments (stage 6a). How to use: docs/server.md.

# The SERVERS project. The DNS project has its own provider in dns.tf.
provider "hcloud" {
  token = var.hcloud_token
}

locals {
  # First boot of the server (it runs once). Changing it later does NOT touch the running server (see the lifecycle
  # below): a new key is added there by hand, and this keeps a rebuilt server in step.
  cloud_init = templatefile("${path.module}/cloud-init.yaml", {
    ssh_public_key     = trimspace(var.ssh_public_key)
    ci_ssh_public_keys = [for k in var.ci_ssh_public_keys : trimspace(k)]
  })
}

resource "hcloud_ssh_key" "deploy" {
  name       = "${var.server_name}-deploy"
  public_key = trimspace(var.ssh_public_key)
}

# Everything not listed here is closed from outside. SSH is open to any address: GitHub's runners (stage 6b)
# have changing IPs. Logging in needs the key.
resource "hcloud_firewall" "web" {
  name = "${var.server_name}-web"

  dynamic "rule" {
    for_each = ["22", "80", "443"]

    content {
      direction  = "in"
      protocol   = "tcp"
      port       = rule.value
      source_ips = ["0.0.0.0/0", "::/0"]
    }
  }
}

resource "hcloud_server" "preview" {
  name         = var.server_name
  server_type  = var.server_type
  location     = var.location
  image        = var.image
  ssh_keys     = [hcloud_ssh_key.deploy.id]
  firewall_ids = [hcloud_firewall.web.id]
  user_data    = local.cloud_init

  lifecycle {
    # Adding a CI key to cloud-init must not replace the running server (it would lose the platform and every env).
    ignore_changes = [user_data]
  }
}
