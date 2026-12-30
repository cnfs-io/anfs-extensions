# The contract's suite for server's aws implementation: OpenTofu's mock provider, so nothing
# reaches AWS and no credential is read. The provider's schema is needed. In a copy of the folder:
#   tofu init -backend=false && tofu test
# The key is made up: no private half exists.

mock_provider "aws" {
  mock_data "aws_ec2_instance_type" {
    defaults = { supported_architectures = ["x86_64"] }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-00000000000000001" }
  }
  mock_data "aws_subnet" {
    defaults = { vpc_id = "vpc-00000000000000001" }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "203.0.113.10" }
  }
}

variables {
  name           = "demo"
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA you@example.com\n"
  ssh_cidrs      = ["203.0.113.7/32"]
}

run "defaults" {
  command = apply

  assert {
    condition     = output.address == "203.0.113.10" && aws_eip.this.instance == aws_instance.this.id
    error_message = "The address is the Elastic IP's, on the server."
  }
  assert {
    condition     = output.user == "admin"
    error_message = "The user is the Debian images'."
  }
  assert {
    condition     = aws_instance.this.instance_type == "t3.small" && aws_instance.this.root_block_device[0].volume_size == 20
    error_message = "A small server with 20 GB by default."
  }
  assert {
    condition     = aws_instance.this.root_block_device[0].encrypted
    error_message = "The disk is encrypted."
  }
  assert {
    condition     = aws_instance.this.metadata_options[0].http_tokens == "required" && aws_instance.this.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "The metadata service takes IMDSv2 only, from the server itself."
  }
  assert {
    condition     = keys(aws_vpc_security_group_ingress_rule.ssh) == ["203.0.113.7/32"] && aws_vpc_security_group_ingress_rule.ssh["203.0.113.7/32"].from_port == 22 && aws_vpc_security_group_ingress_rule.ssh["203.0.113.7/32"].to_port == 22
    error_message = "SSH is open to the network named, and to no other."
  }
  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.web : "${r.cidr_ipv4} ${r.from_port}-${r.to_port}"]) == toset(["0.0.0.0/0 80-80", "0.0.0.0/0 443-443"])
    error_message = "HTTP and HTTPS are open to everyone, and nothing else is."
  }
  assert {
    condition     = one(one(data.aws_ami.debian.filter).values) == "debian-13-amd64-*" && data.aws_ami.debian.owners == tolist(["136693071363"])
    error_message = "The image is Debian 13's, for the type's processor, from Debian's own account."
  }
}

run "a_newer_image_leaves_the_server" {
  command = apply

  override_data {
    target = data.aws_ami.debian
    values = { id = "ami-00000000000000002" }
  }

  assert {
    condition     = data.aws_ami.debian.id == "ami-00000000000000002" && aws_instance.this.ami == "ami-00000000000000001"
    error_message = "A server keeps the image it was made from."
  }
}

run "size_disk_and_open_ssh" {
  command = plan

  variables {
    size      = "large"
    disk      = 100
    ssh_cidrs = ["0.0.0.0/0"]
  }

  assert {
    condition     = aws_instance.this.instance_type == "t3.large" && aws_instance.this.root_block_device[0].volume_size == 100
    error_message = "The size and the disk are the deployment's."
  }
  assert {
    condition     = keys(aws_vpc_security_group_ingress_rule.ssh) == ["0.0.0.0/0"]
    error_message = "SSH is open to everyone where the deployment says so."
  }
}

run "arm_in_a_given_subnet" {
  command = plan

  variables {
    instance_type = "t4g.small"
    subnet_id     = "subnet-00000000000000001"
  }

  override_data {
    target = data.aws_ec2_instance_type.this
    values = { supported_architectures = ["arm64"] }
  }

  assert {
    condition     = aws_instance.this.instance_type == "t4g.small" && one(one(data.aws_ami.debian.filter).values) == "debian-13-arm64-*"
    error_message = "The type given is used, with the image for its processor."
  }
  assert {
    condition     = aws_instance.this.subnet_id == "subnet-00000000000000001" && aws_security_group.this.vpc_id == "vpc-00000000000000001"
    error_message = "The server is in the subnet given, its rules in that subnet's VPC."
  }
}

run "no_ssh_network_is_refused" {
  command = plan
  variables {
    ssh_cidrs = []
  }
  expect_failures = [var.ssh_cidrs]
}

run "an_address_without_its_prefix_is_refused" {
  command = plan
  variables {
    ssh_cidrs = ["203.0.113.7"]
  }
  expect_failures = [var.ssh_cidrs]
}

run "a_network_not_by_its_first_address_is_refused" {
  command = plan
  variables {
    ssh_cidrs = ["198.51.100.7/24"]
  }
  expect_failures = [var.ssh_cidrs]
}

run "an_ipv6_network_is_refused" {
  command = plan
  variables {
    ssh_cidrs = ["2001:db8::/32"]
  }
  expect_failures = [var.ssh_cidrs]
}

run "text_that_is_no_public_key_is_refused" {
  command = plan
  variables {
    ssh_public_key = "not a public key"
  }
  expect_failures = [var.ssh_public_key]
}

run "an_unknown_size_is_refused" {
  command = plan
  variables {
    size = "t3.small"
  }
  expect_failures = [var.size]
}

run "a_disk_smaller_than_the_image_is_refused" {
  command = plan
  variables {
    disk = 4
  }
  expect_failures = [var.disk]
}

run "a_name_aws_would_refuse_is_refused" {
  command = plan
  variables {
    name = "My Server"
  }
  expect_failures = [var.name]
}
