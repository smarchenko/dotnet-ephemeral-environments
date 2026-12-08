# The zone of the domain is NOT managed here: it is created once by hand (docs/server.md) and shared by
# everything on the domain. This project only adds its own record to it.
#
# The zone lives in its own Hetzner project: the token Traefik needs on the server (for certificates) can then
# change DNS only, not servers.
provider "hcloud" {
  alias = "dns"
  token = var.dns_token
}

# *.preview.<domain> -> the server: every env's <env>.preview and <env>-api.preview.
resource "hcloud_zone_rrset" "preview_wildcard" {
  provider = hcloud.dns
  zone     = var.domain
  name     = "*.${var.preview_label}"
  type     = "A"
  ttl      = 300
  records  = [{ value = hcloud_server.preview.ipv4_address }]
}
