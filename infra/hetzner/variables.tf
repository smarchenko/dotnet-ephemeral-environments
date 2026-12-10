# Values come from TF_VAR_<name> environment variables or a git-ignored terraform.tfvars
# (docs/server.md, terraform.tfvars.example).

variable "hcloud_token" {
  description = "Read & Write API token of the SERVERS project."
  type        = string
  sensitive   = true
}

variable "dns_token" {
  description = "Read & Write API token of the DNS project. Later also given to Traefik on the server."
  type        = string
  sensitive   = true
}

variable "domain" {
  description = "Your domain, e.g. example.com. Its DNS zone must exist in the DNS project."
  type        = string
}

variable "ssh_public_key" {
  description = "Public key (the .pub file) allowed to log in as the user deploy."
  type        = string

  validation {
    condition     = startswith(var.ssh_public_key, "ssh-")
    error_message = "Give the public key (the content of the .pub file, it starts with ssh-), never the private one."
  }
}

variable "ci_ssh_public_keys" {
  description = "Public keys (.pub content) of the CI that deploys from GitHub (stage 6b): authorised for the user deploy, after ssh_public_key. Only a server built from scratch gets them from here; the running one gets them by hand (docs/server.md)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for k in var.ci_ssh_public_keys : startswith(trimspace(k), "ssh-")])
    error_message = "Give public keys (the content of a .pub file, starting with ssh-), never a private key, and no empty entries."
  }
}

variable "preview_label" {
  description = "Environments live under <env>.<preview_label>.<domain>."
  type        = string
  default     = "preview"
}

variable "server_name" {
  type    = string
  default = "ee-preview"
}

variable "server_type" {
  description = "x86, shared vCPU, 4 GB. Change it if Hetzner has none of this type to offer."
  type        = string
  default     = "cx23"
}

variable "location" {
  description = "Hetzner location in the EU: nbg1, fsn1 or hel1."
  type        = string
  default     = "nbg1"
}

variable "image" {
  description = "Server operating system."
  type        = string
  default     = "ubuntu-26.04"
}
