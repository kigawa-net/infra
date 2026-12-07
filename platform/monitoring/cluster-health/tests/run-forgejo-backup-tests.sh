#!/usr/bin/env bash
# forgejo-backup-rules.yml の PromQL の単体テストを実行する。
# PrometheusRule(CR)の spec.groups を取り出し、promtool check rules / test rules を実行する。
# promtool は、環境変数 PROMTOOL、PATH の順に探し、無ければ docker の prom/prometheus イメージを使う。
# 実行: platform/monitoring/cluster-health/tests/run-forgejo-backup-tests.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
rules="$here/../forgejo-backup-rules.yml"
image="prom/prometheus:v2.49.1"

work="$(mktemp -d)"
chmod 755 "$work"  # docker コンテナ(非 root)から読めるように
trap 'rm -rf "$work"' EXIT

python3 - "$rules" "$work/forgejo-backup-rules.yml" <<'PY'
import sys, yaml
src, dst = sys.argv[1], sys.argv[2]
with open(src) as f:
    doc = yaml.safe_load(f)
with open(dst, "w") as f:
    yaml.safe_dump({"groups": doc["spec"]["groups"]}, f, allow_unicode=True, sort_keys=False)
PY
cp "$here/forgejo-backup-rules_test.yml" "$work/"
chmod 644 "$work"/*.yml

run_promtool() {
  local pt="${PROMTOOL:-$(command -v promtool || true)}"
  if [ -n "$pt" ]; then
    (cd "$work" && "$pt" "$@")
  else
    docker run --rm -v "$work":/w -w /w --entrypoint promtool "$image" "$@"
  fi
}

run_promtool check rules forgejo-backup-rules.yml
run_promtool test rules forgejo-backup-rules_test.yml
