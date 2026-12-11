#!/usr/bin/env bash
# 実機・Docker・Bitwarden に触れないモジュールテストを、まとめて実行する。
# CI(`.github/workflows/module-tests.yml`)と、手元の確認の両方で使う。
#
# Docker が必要なテストは、ここには入れない(テストが前提とするイメージ・
# ネットワークを用意していないため。実行すると「0 passed, 0 failed」で
# 成功に見えることがあるので、明示的に外す)。
#   - hardware/modules/bgp-frr/test-reload.sh
#   - hardware/modules/bgp-frr/test-ibgp-timers.sh
#   - hardware/modules/etcd-backup/test-restore.sh
#   - hardware/modules/wireguard/test-render.sh
set -Eeuo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$here"

tests=(
  lib/test-secret-stage.sh
  lib/test-secret-get.sh
  lib/test-bws-retry.sh
  lib/test-sudo-password-quote.sh
  scripts/test-check-keycloak-client-registration.sh

  hardware/k8s-worker5/test-maas-shutdown-target.sh

  hardware/modules/apt-upgrade-window/test-apt-upgrade-window.sh
  hardware/modules/cloudflared/test-cloudflared.sh
  hardware/modules/etcd-backup/test-etcd-backup.sh
  hardware/modules/frr-overlay-peer/test-frr-overlay-peer.sh
  hardware/modules/gre-overlay-tunnel/test-gre-overlay.sh
  hardware/modules/karmada-cp-member/test-karmada-cp-member.sh
  hardware/modules/karmada-etcd-member/test-karmada-etcd-member.sh
  hardware/modules/kube-vip/test-kube-vip-health.sh
  hardware/modules/maas-rack/test-maas-rack-shim.sh
  hardware/modules/maas-rack/test-maas-rack-upgrade.sh
  hardware/modules/maas-rack/test-maas-rack.sh
  hardware/modules/maas-rack/test-maas-wol-webhook.sh
  hardware/modules/manifests-guard/test-manifests-guard.sh
  hardware/modules/needrestart-exclude/test-needrestart-exclude.sh
  hardware/modules/nfs-server/test-nfs-server-setup.sh
  hardware/modules/docker-engine/test-docker-engine-setup.sh
  hardware/modules/openbao-auto-unseal/test-openbao-auto-unseal.sh
  hardware/modules/openbao-backup/test-openbao-backup.sh
  hardware/modules/openbao-node/test-openbao-node.sh
  hardware/modules/overlay-allow-source/test-overlay-allow-source.sh
  hardware/modules/overlay-firewall/test-overlay-fw-iptables.sh
  hardware/modules/static-network/test-static-network.sh
  hardware/modules/wg-conf-table-off/test-wg-conf-table-off.sh
)

failed=0
for t in "${tests[@]}"; do
  printf '\n== %s\n' "$t"
  if ! bash "$t"; then
    failed=$((failed + 1))
    printf 'FAILED: %s\n' "$t" >&2
  fi
done

if [ "$failed" -ne 0 ]; then
  printf '\n%d test script(s) failed\n' "$failed" >&2
  exit 1
fi
printf '\nall %d test scripts passed\n' "${#tests[@]}"
