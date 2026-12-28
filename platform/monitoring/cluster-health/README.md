# cluster-health (PrometheusRule)

ArgoCD Application `prometheus-monitoring`（namespace `argocd`）が
このディレクトリを `revision: main` / `path: platform/monitoring/cluster-health`
で監視し、`prometheus` namespace に適用します。

- `forgejo-backup-rules.yml`: Forgejo バックアップ（毎日 03:00）の停滞・失敗
- `ceph-health-rules.yml`: Ceph の HEALTH_ERR / PG 不足 / OSD down / degraded / **OSD・クラスタの nearfull・full**
- `node-io-pressure-rules.yml`: ノードの **I/O 飽和（PSI io full）** と kubelet の sandbox/container 操作エラー
- `kubelet-log-rules.yml` / `worker-host-kubelet-log.yml`: 全 worker の kubelet/containerd ログの件数（`is reserved for` / `failed to delete task`）を textfile exporter 経由で直接監視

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

## ノードの I/O 飽和アラート（2026-12-28 追加）

2026-10-02 の worker5 障害では、root fs が HDD の頃に **PSI io full が 64〜70% のまま持続**し、
`jbd2/dm-3-8` が D 状態で張り付いて Pod が起動しなくなった。既存の `NodeIOWaitHigh`（CPU iowait）は
CPU 側の待ちしか見ておらず、PSI の full は見ていなかった。指標は node_exporter の
`node_pressure_io_stalled_seconds_total`（PSI io full の累積秒）。`rate(...[5m])` が 0.5 なら、
直近 5 分の 50% の時間、全タスクが I/O 待ちで停止していたことになる。

| アラート | 条件 | 重症度 |
|---|---|---|
| `NodeIOPressureHigh` | PSI io full > 50%（15 分） | warning |
| `NodeIOPressureCritical` | PSI io full > 80%（10 分） | critical |
| `KubeletRuntimeOperationErrors` | `run_podsandbox` / `remove_podsandbox` / `podsandbox_status` / `create_container` / `start_container` / `remove_container` エラー > 0.01/s（10 分） | warning |

※ `operation_type` ラベルの実際の値は `run_podsandbox`（アンダースコアなし）。[初回 PR](https://git.kigawa.net/kigawa-net/infra/pulls/86) で `run_pod_sandbox` と書いて一致しなかったので修正した。

閾値は 2026-12-28 時点の実測に合わせた。平常時（avg1h）でも Ceph OSD の HDD 由来で 20〜42%、
7 日最大は再起動直後の起動集中で 83% なので、20% だと常時発火する。`job="node-exporter"` に
絞るのは `node` ラベルが付くのがこの scrape だけだから（`kubernetes-pods` 側には無い）。

`KubeletRuntimeOperationErrors` は、ログ基盤（Loki 等）が無いので containerd の
`is reserved for` / `failed to delete task` を直接数えられず、kubelet のランタイム操作エラー指標で
代理している。`is reserved for` の確認はノード上で
`journalctl -u kubelet --since '30 min ago' | grep 'is reserved for'` を実行する。

## kubelet / containerd のログ件数アラート（2026-12-28 追加）

ログ基盤（Loki 等）が無いため、各 worker のホストの node_exporter（systemd）に textfile collector を足し、
`journalctl` の件数を数える小さなスクリプトを 1 分毎の systemd timer で回してメトリクスにしている。
2026-10-02 の worker5 障害では `is reserved for` が 23626 回、`failed to delete task` が 8734 回出た。

| アラート | 条件 | 重症度 |
|---|---|---|
| `KubeletLogReservedSandbox` | `increase(kubelet_log_reserved_total[10m]) > 0`（5 分） | warning |
| `ContainerdLogFailedDeleteTask` | `increase(containerd_log_failed_delete_task_total[10m]) > 0`（5 分） | warning |

- 各 worker のセットアップ（terraform 管理: `hardware/k8s-worker{1,3,4,5}/main.tf`）:
  - `module "node_exporter"` に `textfile_directory = "/var/lib/node_exporter/textfile"` を指定（`--collector.textfile.directory`）
  - `module "kubelet_log_metrics"`（`hardware/modules/kubelet-log-metrics`）が以下を配置:
    - `/usr/local/bin/kubelet-log-metrics.sh` → `/var/lib/node_exporter/textfile/kubelet_log.prom`
    - `/etc/systemd/system/kubelet-log-metrics.{service,timer}`（1 分毎）
- 全 worker（worker1/3/4/5）のホスト node_exporter の textfile を ScrapeConfig `worker-host-kubelet-log`（`job="node-host-log"`）で scrape する。

## なぜ k8s-system ではなくここか

`kigawa01/k8s-system` の main が別作業で頻繁に force-push（mirror push）され、
マージした監視ルールとタグが削除されたため、監視だけをこの公開リポジトリに置いています。
ArgoCD は `https://github.com/kigawa-net/infra.git` を無認証で取得できます。

ルールを変更するときは、このディレクトリを編集して main にマージしてください。
