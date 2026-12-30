# server on AWS: an EC2 instance from Debian's own image, with an Elastic IP. The provider is
# configured by pim's root module, from the target: the region from its config:, the credential
# from its environment (AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY).
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "name" {
  type        = string
  description = "The server's name"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,61}[a-z0-9]$", var.name))
    error_message = "A name is 2 to 63 lower-case letters, digits and dashes, from a letter to a letter or digit."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "The public key that may log in, as text"

  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa) [A-Za-z0-9+/=]+( [^\\n]*)?\\n?$", var.ssh_public_key))
    error_message = "The key is the one line of a .pub file, ssh-ed25519 or ssh-rsa (the two EC2 takes)."
  }
}

variable "ssh_cidrs" {
  type        = set(string)
  description = "The IPv4 networks SSH is open to"

  validation {
    condition     = length(var.ssh_cidrs) > 0
    error_message = "Name one network at least: nothing else could log in."
  }
  # cidrnetmask takes IPv4 only; AWS stores a network by its first address
  validation {
    condition     = alltrue([for c in var.ssh_cidrs : can(cidrnetmask(c)) && try(cidrsubnet(c, 0, 0) == c, false)])
    error_message = "Each is an IPv4 network by its first address: 203.0.113.7/32, 198.51.100.0/24."
  }
}

variable "size" {
  type        = string
  description = "small, medium or large"
  default     = "small"

  validation {
    condition     = contains(["small", "medium", "large"], var.size)
    error_message = "The size is small, medium or large."
  }
}

variable "disk" {
  type        = number
  description = "The disk, in GB"
  default     = 20

  validation {
    condition     = var.disk >= 8 && floor(var.disk) == var.disk
    error_message = "The disk is a whole number of GB, 8 (the image's own) or more."
  }
}

variable "instance_type" {
  type        = string
  description = "AWS's own: an EC2 instance type in place of size's; one for another processor (t4g.small, ARM) only when the server is made: later it replaces the server"
  default     = null
}

variable "subnet_id" {
  type        = string
  description = "AWS's own: a public subnet (its route goes to an internet gateway), given when the server is made: another later replaces it; default: AWS chooses one of the default VPC's"
  default     = null
}

locals {
  types         = { small = "t3.small", medium = "t3.medium", large = "t3.large" }
  instance_type = coalesce(var.instance_type, local.types[var.size])
  arm           = contains(data.aws_ec2_instance_type.this.supported_architectures, "arm64")
}

data "aws_ec2_instance_type" "this" {
  instance_type = local.instance_type
}

# Debian 13's latest, from Debian's own account (https://wiki.debian.org/Cloud/AmazonEC2Image/Trixie)
data "aws_ami" "debian" {
  owners      = ["136693071363"]
  most_recent = true

  filter {
    name   = "name"
    values = ["debian-13-${local.arm ? "arm64" : "amd64"}-*"]
  }
}

data "aws_subnet" "given" {
  count = var.subnet_id == null ? 0 : 1
  id    = var.subnet_id
}

# The names AWS keeps for good (the key's, the group's) are the first one given: a new one would
# replace the key and, with it, the server. A rename changes the Name tags alone.
resource "aws_key_pair" "this" {
  key_name   = "server-${var.name}"
  public_key = trimspace(var.ssh_public_key)

  lifecycle {
    ignore_changes = [key_name]
  }
}

resource "aws_security_group" "this" {
  name        = "server-${var.name}"
  description = "HTTP and HTTPS from everyone, SSH from the networks named"
  vpc_id      = one(data.aws_subnet.given[*].vpc_id)
  tags        = { Name = var.name }

  lifecycle {
    ignore_changes = [name]
  }
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  for_each          = var.ssh_cidrs
  security_group_id = aws_security_group.this.id
  description       = "SSH"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each          = { HTTP = 80, HTTPS = 443 }
  security_group_id = aws_security_group.this.id
  description       = each.key
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.this.id
  description       = "Everything out"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_instance" "this" {
  ami                    = data.aws_ami.debian.id
  instance_type          = local.instance_type
  key_name               = aws_key_pair.this.key_name
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.this.id]
  tags                   = { Name = var.name }
  volume_tags            = { Name = var.name }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.disk
    encrypted   = true
  }

  # IMDSv2 only, and one hop: the server reads its metadata, a container on it does not
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  # A newer image is for a new server: this one updates itself with apt, never by replacement
  lifecycle {
    ignore_changes = [ami]
  }

  # Up with its network open; and a destroy that keeps the server keeps its rules
  depends_on = [
    aws_vpc_security_group_ingress_rule.ssh,
    aws_vpc_security_group_ingress_rule.web,
    aws_vpc_security_group_egress_rule.all,
  ]
}

resource "aws_eip" "this" {
  domain   = "vpc"
  instance = aws_instance.this.id
  tags     = { Name = var.name }
}

output "address" {
  value = aws_eip.this.public_ip
}

# The Debian images' user
output "user" {
  value = "admin"
}
