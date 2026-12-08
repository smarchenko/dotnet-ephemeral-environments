# DNS lives in its own Hetzner project: the token Traefik needs on the server (for certificates) can then
# change DNS only, not servers.
provider "hcloud" {
  alias = "dns"
  token = var.dns_token
}

resource "hcloud_zone" "main" {
  provider = hcloud.dns
  name     = var.domain
  mode     = "primary"

  # Your other names on this domain will live here too. To remove the server only:
  # terraform destroy -target=hcloud_server.preview
  lifecycle {
    prevent_destroy = true
  }
}

# *.preview.<domain> -> the server: every env's <env>.preview and <env>-api.preview.
resource "hcloud_zone_rrset" "preview_wildcard" {
  provider = hcloud.dns
  zone     = hcloud_zone.main.name
  name     = "*.${var.preview_label}"
  type     = "A"
  ttl      = 300
  records  = [{ value = hcloud_server.preview.ipv4_address }]
}
