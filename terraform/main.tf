locals {
  servers = {
    app01  = { id = 201, ip = "10.10.10.30", memory = 2048, disk = 20 }
    siem01 = { id = 202, ip = "10.10.10.50", memory = 4096, disk = 40 }
  }
}

resource "proxmox_virtual_environment_vm" "app01" {
  name      = "app01"
  node_name = "pve"
  vm_id     = local.servers.app01.id

  agent {
    enabled = false
  }
  clone {
    vm_id = 9000
  }
  cpu {
    cores = 2
    type  = "host"
  }
  memory {
    dedicated = local.servers.app01.memory
  }
  disk {
    datastore_id = "local-lvm"
    interface    = "scsi0"
    size         = local.servers.app01.disk
  }
  network_device {
    bridge = "vmbr1"
  }
  initialization {
    ip_config {
      ipv4 {
        address = "${local.servers.app01.ip}/24"
        gateway = "10.10.10.1"
      }
    }
    dns {
      servers = ["10.10.10.10"]
      domain  = "corp.acme.local"
    }
    user_account {
      username = "opsadmin"
      keys     = ["<OPS01_SSH_PUBLIC_KEY>"]
    }
  }
}
