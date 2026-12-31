# On the mock provider: no tenant, no key.
mock_provider "rws" {
  mock_resource "rws_vm" {
    defaults = { user = "debian" }
  }
  mock_resource "rws_public_address" {
    defaults = { address = "203.0.113.20" }
  }
}

variables {
  name           = "demo"
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA demo\n"
  ssh_cidrs      = ["203.0.113.7/32", "198.51.100.0/24"]
}

run "a_server_by_default" {
  assert {
    condition     = rws_vm.this.cores == 2 && rws_vm.this.memory == "2G" && rws_vm.this.disk == "20G" && rws_vm.this.image == "debian-13"
    error_message = "A small Debian 13 server with 20 GB of disk."
  }
  assert {
    condition     = rws_vm.this.public_address_name == "demo" && rws_vm.this.security_groups == toset(["demo"])
    error_message = "The server has its own address and its own group."
  }
  assert {
    condition = toset([for r in rws_security_group.this.rules : "${r.protocol} ${r.port} ${r.from}"]) == toset([
      "tcp 80 0.0.0.0/0", "tcp 443 0.0.0.0/0", "tcp 22 203.0.113.7/32", "tcp 22 198.51.100.0/24",
    ])
    error_message = "HTTP and HTTPS from everyone, SSH from the networks named, nothing else."
  }
  assert {
    condition     = output.address == "203.0.113.20" && output.user == "debian"
    error_message = "The static address, and the user who logs in."
  }
}

run "another_key_later_leaves_the_server" {
  variables {
    ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB other"
  }
  assert {
    condition     = strcontains(rws_vm.this.ssh_public_key, "IAAAA")
    error_message = "A server keeps the key it was made with."
  }
}

run "a_bigger_disk" {
  variables {
    disk = 40
  }
  assert {
    condition     = rws_vm.this.disk == "40G"
    error_message = "The disk is the deployment's."
  }
}

run "a_size_rws_has_no_room_for_is_refused" {
  command = plan
  variables {
    size = "medium"
  }
  expect_failures = [var.size]
}

run "no_ssh_network_is_refused" {
  command = plan
  variables {
    ssh_cidrs = []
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

run "text_that_is_no_public_key_is_refused" {
  command = plan
  variables {
    ssh_public_key = "not a public key"
  }
  expect_failures = [var.ssh_public_key]
}

run "a_name_rws_would_refuse_is_refused" {
  command = plan
  variables {
    name = "a-name-of-more-than-20-letters"
  }
  expect_failures = [var.name]
}

run "a_disk_smaller_than_10_is_refused" {
  command = plan
  variables {
    disk = 8
  }
  expect_failures = [var.disk]
}
