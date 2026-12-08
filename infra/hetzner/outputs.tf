output "server_ip" {
  description = "IPv4 of the server (ssh deploy@<this>)."
  value       = hcloud_server.preview.ipv4_address
}
