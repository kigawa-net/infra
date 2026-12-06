# cluster-health (PrometheusRule)

ArgoCD Application `prometheus-monitoring`（namespace `argocd`）が
このディレクトリを `revision: main` / `path: platform/monitoring/cluster-health`
で監視し、`prometheus` namespace に適用します。

- `forgejo-backup-rules.yml`: Forgejo バックアップ（毎日 03:00）の停滞・失敗
- `ceph-health-rules.yml`: Ceph の HEALTH_ERR / PG 不足 / OSD down / degraded

## なぜ k8s-system ではなくここか

`kigawa01/k8s-system` の main が別作業で頻繁に force-push（mirror push）され、
マージした監視ルールとタグが削除されたため、監視だけをこの公開リポジトリに置いています。
ArgoCD は `https://github.com/kigawa-net/infra.git` を無認証で取得できます。

ルールを変更するときは、このディレクトリを編集して main にマージしてください。
