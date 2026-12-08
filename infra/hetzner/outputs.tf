output "server_ip" {
  description = "IPv4 of the server (ssh deploy@<this>)."
  value       = hcloud_server.preview.ipv4_address
}

output "nameservers" {
  description = "Set these as the domain's nameservers at the registrar (Porkbun)."
  value       = hcloud_zone.main.authoritative_nameservers.assigned
}
