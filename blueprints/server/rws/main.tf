# server on RWS: one of a tenant's virtual machines, with a static public address and a security
# group. The provider is configured by pim's root module: RWS_ENDPOINT, RWS_ACCESS_KEY and
# RWS_SECRET_KEY from its environment. It is in no registry yet: its README ("Install") says how
# OpenTofu finds it (https://github.com/rws-io/terraform-provider-rws).
terraform {
  required_providers {
    rws = {
      source  = "rws-io/rws"
      version = "~> 0.3"
    }
  }
}

variable "name" {
  type        = string
  description = "The server's name; another one later is another server"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,18}[a-z0-9]$", var.name))
    error_message = "A name is 2 to 20 lower-case letters, digits and dashes, from a letter to a letter or digit."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "The public key that may log in, as text"

  validation {
    condition     = can(regex("^(ssh|ecdsa|sk)-[a-z0-9@.-]+ [A-Za-z0-9+/=]+( [^\\n]*)?\\n?$", var.ssh_public_key))
    error_message = "The key is the one line of a .pub file."
  }
}

variable "ssh_cidrs" {
  type        = set(string)
  description = "The IPv4 networks SSH is open to"

  validation {
    condition     = length(var.ssh_cidrs) > 0
    error_message = "Name one network at least: nothing else could log in."
  }
  # cidrnetmask takes IPv4 only
  validation {
    condition     = alltrue([for c in var.ssh_cidrs : can(cidrnetmask(c)) && try(cidrsubnet(c, 0, 0) == c, false)])
    error_message = "Each is an IPv4 network by its first address: 203.0.113.7/32, 198.51.100.0/24."
  }
}

variable "size" {
  type        = string
  description = "small: RWS has no room for medium and large yet"
  default     = "small"

  # Refused, never made small in silence
  validation {
    condition     = contains(keys(local.sizes), var.size)
    error_message = "On RWS the size is small (2 GB of memory) for now: its cluster has no room for medium or large."
  }
}

variable "disk" {
  type        = number
  description = "The disk, in GB"
  default     = 20

  validation {
    condition     = var.disk >= 10 && floor(var.disk) == var.disk
    error_message = "The disk is a whole number of GB, 10 or more."
  }
}

locals {
  sizes = { small = { cores = 2, memory = "2G" } }
}

resource "rws_public_address" "this" {
  name = var.name
}

resource "rws_security_group" "this" {
  name = var.name
  rules = concat(
    [for port in ["80", "443"] : { protocol = "tcp", port = port, from = "0.0.0.0/0" }],
    [for cidr in var.ssh_cidrs : { protocol = "tcp", port = "22", from = cidr }],
  )
}

resource "rws_vm" "this" {
  name                = var.name
  image               = "debian-13" # the newest when it is made; a newer one later changes nothing
  cores               = local.sizes[var.size].cores
  memory              = local.sizes[var.size].memory
  disk                = "${var.disk}G"
  ssh_public_key      = trimspace(var.ssh_public_key)
  public_address_name = rws_public_address.this.name
  security_groups     = [rws_security_group.this.name]

  # Another key would make the server anew, without its data: it is changed on the server
  lifecycle {
    ignore_changes = [ssh_public_key]
  }
}

output "address" {
  description = "The server's public IPv4 address"
  value       = rws_public_address.this.address
}

output "user" {
  description = "The user SSH logs in as"
  value       = rws_vm.this.user
}
