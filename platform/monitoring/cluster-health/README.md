# cluster-health (PrometheusRule)

ArgoCD Application `prometheus-monitoring`（namespace `argocd`）が
このディレクトリを `revision: main` / `path: platform/monitoring/cluster-health`
で監視し、`prometheus` namespace に適用します。

- `forgejo-backup-rules.yml`: Forgejo バックアップ（毎日 03:00）の停滞・失敗
- `ceph-health-rules.yml`: Ceph の HEALTH_ERR / PG 不足 / OSD down / degraded / **OSD・クラスタの nearfull・full**

## Ceph の容量アラート（2026-12-06 追加）

`ceph_health_status >= 2` は **HEALTH_ERR のみ**を見るので、HEALTH_WARN の
「2 nearfull osd(s)」「12 pool(s) nearfull」は無反応だった。OSD が full に達すると
Ceph は書き込みを拒否するため、**S3（RGW）への録音保存と MariaDB（RBD）が同時に止まる**。

| アラート | 条件 | 重症度 |
|---|---|---|
| `CephOSDNearFull` | 1 OSD の使用率が 85% 超（30 分） | warning |
| `CephOSDFull` | 1 OSD の使用率が 95% 超（10 分） | critical |
| `CephClusterNearFull` | クラスタ全体が 85% 超（30 分） | warning |

閾値は Ceph の既定レシオ（`osd_nearfull_ratio` / `osd_full_ratio` は未設定＝既定の
0.85 / 0.95）に合わせている。指標は ceph mgr の prometheus モジュールの
`ceph_osd_stat_bytes_used / ceph_osd_stat_bytes`（`ceph osd df` の %USE と一致）。

nearfull は**バックフィルも止める**ので、リカバリ中のクラスタでは
「misplaced が減らない」の原因にもなる。まず `ceph osd df` で偏りを見る。

## なぜ k8s-system ではなくここか

`kigawa01/k8s-system` の main が別作業で頻繁に force-push（mirror push）され、
マージした監視ルールとタグが削除されたため、監視だけをこの公開リポジトリに置いています。
ArgoCD は `https://github.com/kigawa-net/infra.git` を無認証で取得できます。

ルールを変更するときは、このディレクトリを編集して main にマージしてください。

## テスト

PromQL の単体テストは `tests/` に置く（k8s-system から移設、2026-12-07）。

```sh
bash platform/monitoring/cluster-health/tests/run-forgejo-backup-tests.sh
```

promtool が無ければ `docker run prom/prometheus` で実行する。
PR と main  push で `.github/workflows/prometheus-rule-tests.yml` が自動実行する。
