locals {
  # 既存の VI_1。extra_instances を使わない呼び出しでは、この文字列が変わらない(再適用されない)ようにする。
  base_conf = <<-CONF
    vrrp_instance VI_1 {
        state ${var.state}
        interface ${var.interface}
        virtual_router_id ${var.virtual_router_id}
        priority ${var.priority}
        advert_int 1
        authentication {
            auth_type PASS
            auth_pass ${var.auth_pass}
        }
        virtual_ipaddress {
            ${var.virtual_ip}
        }
    }
    CONF

  # ヘルスチェック(IP 転送が有効で、BGP が :179 で待ち受け中で、kube-proxy が healthz に 200 を返す)。
  # BIRD でも FRR でも動く条件にしている。
  # kube-proxy を見るのは、worker の 10.0.0.0/24 宛の通信が、この VIP の MASTER 1 台に集まるため(#241、#250)。
  # MASTER で kube-proxy だけが壊れると、サービスの VIP(kube-ipvs0 / lo)を受けて振り分けられず、
  # VIP が移らないまま worker の DNS・API などが途切れる(#252)。curl のタイムアウトは interval(2 秒)より短くする。
  check_core_router_script = <<-SCRIPT
    #!/bin/bash
    [ "$(sysctl -n net.ipv4.ip_forward)" = "1" ] || exit 1
    ss -H -ltn 'sport = :179' | grep -q . || exit 1
    [ "$(curl -s -m 1 -o /dev/null -w '%%{http_code}' http://127.0.0.1:10256/healthz)" = "200" ] || exit 1
    SCRIPT

  # vrrp_script を使うには enable_script_security が必要(無いと keepalived が SECURITY VIOLATION で拒否する)。
  # スクリプトは root 所有の 0755 で /etc/keepalived に置くので、script_user は root にする。
  extra_conf = length(var.extra_instances) == 0 ? "" : <<-CONF
    global_defs {
        enable_script_security
        script_user root
    }

    vrrp_script chk_core_router {
        script "/etc/keepalived/check-core-router.sh"
        interval 2
        fall 2
        rise 2
        weight -30
    }
    %{~for inst in var.extra_instances}
    vrrp_instance ${inst.name} {
        state ${inst.state}
        interface ${var.interface}
        virtual_router_id ${inst.virtual_router_id}
        priority ${inst.priority}
        advert_int 1
        authentication {
            auth_type PASS
            auth_pass ${var.auth_pass}
        }
        virtual_ipaddress {
            ${inst.virtual_ip}
        }
    %{~if inst.check_core_router}
        track_script {
            chk_core_router
        }
    %{~endif}
    }
    %{~endfor}
    CONF

  keepalived_conf = "${local.base_conf}${local.extra_conf}"
}

locals {
  keepalived_secret_dir          = "/dev/shm/keepalived-secrets"
  keepalived_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
  keepalived_check_install       = length(var.extra_instances) > 0 ? "install -m 0755 /tmp/check-core-router.sh /etc/keepalived/check-core-router.sh" : "true"
}

resource "null_resource" "keepalived" {
  # extra_instances を使わない呼び出しでは、triggers を従来と同じにする(再適用されない)。
  triggers = merge(
    {
      host           = var.host
      conf_hash      = sha256(local.keepalived_conf)
      script_version = "3"
    },
    length(var.extra_instances) > 0 ? { check_hash = sha256(local.check_core_router_script) } : {}
  )

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.keepalived_secret_stage_script
    destination = "/tmp/keepalived-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.keepalived_secret_dir} bash /tmp/keepalived-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.keepalived_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.keepalived_conf
    destination = "/tmp/keepalived.conf"
  }

  provisioner "file" {
    content     = local.check_core_router_script
    destination = "/tmp/check-core-router.sh"
  }

  provisioner "remote-exec" {
    # apt-get の dpkg ロック待ち・リトライは、これまでどおり 1 つの root シェルで行う。
    # sudo パスワードは tmpfs のファイルから標準入力で渡す(#441)。
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.keepalived_secret_dir} bash /tmp/keepalived-secret-stage.sh run -- bash -c 'wait_lock() { for i in $(seq 1 60); do fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1 || return 0; sleep 5; done; return 1; }; for a in $(seq 1 20); do wait_lock; DEBIAN_FRONTEND=noninteractive apt-get update -y && break; sleep 5; done; for a in $(seq 1 20); do wait_lock; DEBIAN_FRONTEND=noninteractive apt-get install -y keepalived && break; sleep 5; done; mkdir -p /etc/keepalived; ${local.keepalived_check_install}; cp /tmp/keepalived.conf /etc/keepalived/keepalived.conf; systemctl enable --now keepalived; systemctl reload-or-restart keepalived; rm -f /tmp/keepalived.conf /tmp/check-core-router.sh' < ${local.keepalived_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/keepalived-secret-stage.sh; exit $rc",
    ]
  }
}
