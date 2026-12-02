locals {
  netplan_config = <<-YAML
    network:
      version: 2
      ethernets:
        ${var.interface}:
          addresses:
          - ${var.primary_cidr}
          - ${var.secondary_cidr}
          nameservers:
            addresses:
    %{~for ns in var.nameservers}
            - ${ns}
    %{~endfor}
          routes:
          - to: default
            via: ${var.primary_gateway}
  YAML
}

locals {
  dual_stack_secret_dir          = "/dev/shm/dual-stack-network-secrets"
  dual_stack_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "dual_stack_network" {
  triggers = {
    host           = var.host
    interface      = var.interface
    netplan_config = local.netplan_config
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.dual_stack_secret_stage_script
    destination = "/tmp/dual-stack-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.dual_stack_secret_dir} bash /tmp/dual-stack-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.dual_stack_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.netplan_config
    destination = "/tmp/60-inuyama-migration.yaml"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.dual_stack_secret_dir} bash /tmp/dual-stack-secret-stage.sh run -- bash -c 'install -m 600 /tmp/60-inuyama-migration.yaml /etc/netplan/60-inuyama-migration.yaml && rm -f /tmp/60-inuyama-migration.yaml && netplan apply && sleep 2 && ip -4 addr show ${var.interface}' < ${local.dual_stack_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/dual-stack-secret-stage.sh; exit $rc",
    ]
  }
}
