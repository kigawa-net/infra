terraform {
  required_providers {
    null = {
      source = "hashicorp/null"
    }
  }
}

locals {
  frr_conf = templatefile("${path.module}/templates/frr.conf.tpl", {
    bgp_router_id      = var.bgp_router_id
    bgp_local_as       = var.bgp_local_as
    bgp_peers          = var.bgp_peers
    ibgp_timers        = var.ibgp_keepalive_seconds != null && var.ibgp_hold_seconds != null ? "${var.ibgp_keepalive_seconds} ${var.ibgp_hold_seconds}" : ""
    kube_vip_as        = var.kube_vip_as
    advertised_vips    = var.advertised_vips
    external_bgp_peers = var.external_bgp_peers

    redistribute_connected_prefixes = var.redistribute_connected_prefixes
    enable_kube_vip_peer            = var.enable_kube_vip_peer
  })

  # Keep these shared files compatible with bgp-bird.
  local_vip_setup = <<-SCRIPT
    #!/bin/bash
    %{~for vip in var.advertised_vips}
    ip addr add ${vip}/32 dev lo 2>/dev/null || true
    %{~endfor}
    SCRIPT
  local_vip_unit  = <<-UNIT
    [Unit]
    Description=Local VIP addresses on loopback
    After=network.target

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/bin/bash /usr/local/bin/local-vip-setup.sh

    [Install]
    WantedBy=multi-user.target
    UNIT

  setup_script = <<-SCRIPT
    #!/bin/bash
    set -euo pipefail
    masked_by_setup=false
    cleanup() {
      if "$masked_by_setup"; then
        systemctl unmask --runtime frr.service
      fi
      rm -f /tmp/frr-module.conf /tmp/frr-local-vip-setup.sh /tmp/frr-local-vip.service /tmp/frr-module-setup.sh
    }
    trap cleanup EXIT

    # 冪等性: FRR が既に動いていて、設定と bgpd=yes が同一なら、停止・再起動しない。
    # zebra は停止時に自分の経路を消すため、不要な再起動は BGP の切断と経路の一時的な消失を招く
    # (CI から ssh で apply している最中に、戻りの経路を失うことがある)。手動で切り替えた
    # ノードに、あとから Terraform を追随させるときも、再起動なしで済む。
    already_running=false
    if systemctl is-active --quiet frr.service \
      && cmp -s /tmp/frr-module.conf /etc/frr/frr.conf \
      && grep -q '^bgpd=yes' /etc/frr/daemons; then
      already_running=true
      echo 'FRR is already running with the same configuration; skipping install/restart'
    fi

    # FRR が動いていて、設定だけが変わったとき(peer・prefix-list・route-map の追加など)は、まず再読み込み(frr-reload.py)を試す。
    # 差分だけを適用するので、既存の BGP セッションと、zebra が持つ経路が消えない(停止・起動だと、iBGP・eBGP が数十秒切れ、
    # 経路が一時的に消える。主のゲートウェイでは、Inuyama ↔ IONOS / Soichiro / Oracle の通信が切れる)。
    # reload が失敗したときだけ、従来どおりの停止・起動に進む(設定ファイルは、すでに置いてあるので、最終的な設定は同じ)。
    reloaded=false
    if ! "$already_running" \
      && systemctl is-active --quiet frr.service \
      && grep -q '^bgpd=yes' /etc/frr/daemons; then
      install -o frr -g frr -m 0640 /tmp/frr-module.conf /etc/frr/frr.conf
      if systemctl reload frr.service; then
        reloaded=true
        echo 'FRR was reloaded with the new configuration (no restart; BGP sessions are kept)'
      else
        echo 'FRR reload failed; falling back to stop/start' >&2
      fi
    fi

    if ! "$already_running" && ! "$reloaded"; then
    # Never override an administrator's mask. Block package postinst auto-start
    # until configuration is installed and BIRD's listener has disappeared.
    case "$(systemctl is-enabled frr.service 2>/dev/null || true)" in
      masked*) echo 'frr.service is already masked; resolve manually first' >&2; exit 1 ;;
    esac
    systemctl mask --runtime frr.service
    masked_by_setup=true

    # Same dpkg wait_lock + 20-attempt pattern as keepalived; exhaustion fails.
    wait_lock() {
      for i in $(seq 1 60); do
        fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1 || return 0
        sleep 5
      done
      return 1
    }
    apt_retry() {
      for a in $(seq 1 20); do
        wait_lock || true
        if DEBIAN_FRONTEND=noninteractive apt-get "$@"; then return 0; fi
        sleep 5
      done
      return 1
    }
    apt_retry update -y
    apt_retry install -y frr

    install -d -o frr -g frr -m 0755 /etc/frr
    if grep -q '^bgpd=' /etc/frr/daemons; then
      sed -i 's/^bgpd=.*/bgpd=yes/' /etc/frr/daemons
    else
      printf '\nbgpd=yes\n' >> /etc/frr/daemons
    fi
    # zebra is always enabled by the FRR service; no zebra=yes toggle needed.
    install -o frr -g frr -m 0640 /tmp/frr-module.conf /etc/frr/frr.conf
    fi

    ip addr del 127.0.0.100/32 dev lo 2>/dev/null || true
    rm -f /etc/netplan/99-bgp-loopback.yaml
    install -m 0755 /tmp/frr-local-vip-setup.sh /usr/local/bin/local-vip-setup.sh
    install -m 0644 /tmp/frr-local-vip.service /etc/systemd/system/local-vip.service
    systemctl daemon-reload
    systemctl enable --now local-vip.service
    systemctl restart local-vip.service

    if ! "$already_running" && ! "$reloaded"; then
    # Only an explicit migration request may remove the BIRD manifest.
    %{if var.stop_bird~}
    rm -f /etc/kubernetes/manifests/bird.yaml
    %{endif~}
    # Existing FRR must release its own socket before the conflict check.
    systemctl stop frr.service
    port_free=false
    for i in $(seq 1 60); do
      listeners=$(ss -H -ltn 'sport = :179')
      if [ -z "$listeners" ]; then port_free=true; break; fi
      sleep 2
    done
    if ! "$port_free"; then
      echo 'TCP port 179 is still in use; FRR was not started' >&2
      exit 1
    fi
    systemctl unmask --runtime frr.service
    masked_by_setup=false
    systemctl enable --now frr
    systemctl restart frr
    fi
    SCRIPT
}

locals {
  frr_secret_dir          = "/dev/shm/bgp-frr-secrets"
  frr_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "frr" {
  triggers = {
    host        = var.host
    config_hash = sha256(local.frr_conf)
    setup_hash  = sha256(local.setup_script)
    vip_hash    = sha256("${local.local_vip_setup}\n${local.local_vip_unit}")
  }

  # iBGP のタイマーは、keepalive と hold を両方指定するか、両方 null にする。hold は keepalive の 3 倍以上。
  # (変数の validation は、Terraform 1.9 未満では、ほかの変数を参照できないため、ここで確かめる。)
  lifecycle {
    precondition {
      condition = (
        (var.ibgp_keepalive_seconds == null && var.ibgp_hold_seconds == null) ||
        (var.ibgp_keepalive_seconds != null && var.ibgp_hold_seconds != null &&
        try(var.ibgp_hold_seconds >= 3 * var.ibgp_keepalive_seconds, false))
      )
      error_message = "ibgp_keepalive_seconds と ibgp_hold_seconds は、両方とも null か、hold >= 3 * keepalive の両方を指定すること。"
    }
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.frr_secret_stage_script
    destination = "/tmp/frr-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.frr_secret_dir} bash /tmp/frr-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.frr_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.frr_conf
    destination = "/tmp/frr-module.conf"
  }
  provisioner "file" {
    content     = local.local_vip_setup
    destination = "/tmp/frr-local-vip-setup.sh"
  }
  provisioner "file" {
    content     = local.local_vip_unit
    destination = "/tmp/frr-local-vip.service"
  }
  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/frr-module-setup.sh"
  }
  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.frr_secret_dir} bash /tmp/frr-secret-stage.sh run -- bash /tmp/frr-module-setup.sh < ${local.frr_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/frr-secret-stage.sh; exit $rc",
    ]
  }
}
