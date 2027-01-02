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
閾値は 2027-01-02 に調整した: 背景ノイズ（worker3 で 24h に +6 件程度の一過性 `NotFound`）で
`> 0` が鳴りすぎたため、reserved `> 3` / failed-delete `> 5`（10 分）にした。

| アラート | 条件 | 重症度 |
|---|---|---|
| `KubeletLogReservedSandbox` | `increase(kubelet_log_reserved_total[10m]) > 3`（5 分） | warning |
| `ContainerdLogFailedDeleteTask` | `increase(containerd_log_failed_delete_task_total[10m]) > 5`（5 分） | warning |

- 各 worker のセットアップ（terraform 管理: `hardware/k8s-worker{1,3,4,5}/main.tf`）:
  - `module "node_exporter"` に `textfile_directory = "/var/lib/node_exporter/textfile"` を指定（`--collector.textfile.directory`）
  - `module "kubelet_log_metrics"`（`hardware/modules/kubelet-log-metrics`）が以下を配置:
    - `/usr/local/bin/kubelet-log-metrics.sh` → `/var/lib/node_exporter/textfile/kubelet_log.prom`
    - `/etc/systemd/system/kubelet-log-metrics.{service,timer}`（1 分毎）
- 全 worker（worker1/3/4/5）のホスト node_exporter の textfile を ScrapeConfig `worker-host-kubelet-log`（`job="node-host-log"`）で scrape する。

## アラート発火時の一次対応（I/O 飽和・sandbox 予約エラー）

2026-10-01 の worker5 障害（PSI io full が 70% 台で持続 → kubelet の `is reserved for` が
59,369 件 → Pod が ContainerCreating で張り付く）の経験から、最初にやることをまとめる。

### 1. ノードの状態を確認する（読み取りのみ）

```bash
ssh k8s-worker5   # ~/.ssh/config の Host。鍵は ~/.ssh/key/id_ed25519
cat /proc/pressure/io            # some/full の avg10/avg60/avg300
cat /proc/loadavg
ps -eo pid,stat,comm | awk '$2 ~ /^D/'   # D 状態のプロセス
df -h /                          # 容量ではなく性能の問題か確認（容量が原因なら別アラート）
```

- D 状態の見分け: `jbd2/dm-3-8` や `kworker/*+flush-*` は root ファイルシステム（LVM）の詰まり。
  `jbd2/rbd*-8` は Ceph RBD のジャーナル（Ceph 側の backfill/recovery や slow OSD の影響）。
- ディスク別のレイテンシは `iostat -x 1`（未導入なら `/proc/diskstats`）。
- 2026-10-27 に worker5 の root は SSD（sdb, CT500MX500SSD1）へ交換済み。
  現在の baseline は PSI io full 15〜25%（Ceph OSD の HDD sdc 由来）。

### 2. 発生源を特定する

```bash
kubectl --context prod get nodes
kubectl --context prod get --raw "/api/v1/namespaces/prometheus/services/prometheus-operated:9090/proxy/api/v1/query?query=rate(node_pressure_io_stalled_seconds_total%7Bjob%3D%22node-exporter%22%7D%5B5m%5D)"
# Ceph 側（worker5 の OSD は sda=osd.11(SSD), sdc=osd.3(HDD SMR), sdd=osd.1(HDD))
kubectl --context prod -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph -s
kubectl --context prod -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph osd df
```

2026-10-01 の直接原因は root ディスク（当時は SMR HDD）の writeback throttling だったが、
root を SSD にしてからは Ceph OSD の HDD（特に sdc = WD40EZAX SMR）が主な発生源。
`osd.3/14 (SMR)` と `osd.11/13 (QLC/DRAM-less)` の扱いは infra#182 / k8s-system#240 で要判断。

### 3. ノードを cordon する（Pod を新規に載せない）

- **worker5 は GitOps 管理**（`kigawa01/k8s-system` の `system/k8s-worker5-node-cordon.yml`）。
  手動 `kubectl uncordon` は ArgoCD の selfHeal で戻される。解除/再適用は PR で行う。
  関連アラート: `Worker5UnexpectedlySchedulable`（cordon が外れたら warning）。
- 他ノードは `kubectl --context prod cordon <node>`。
- cordon 後、`kubectl --context prod get pods -A --field-selector spec.nodeName=<node>` で
  詰まっている Pod を確認する。I/O が落ち着いたら uncordon。

### 4. sandbox 予約エラー（`is reserved for`）が出たとき

```bash
sudo journalctl -u kubelet --since '30 min ago' | grep -c 'is reserved for'
sudo journalctl -u containerd --since '30 min ago' | grep -c 'failed to delete task'
crictl pods; crictl ps -a          # sudo が必要（/run/containerd が root のみ）
```

- `containerd` の再起動では **直らない**（2026-10-03 実測: 再起動前後で 1,613 件のまま。
  名前予約は boltdb の `meta.db` に永続化されるため。containerd v2 の既知リーク）。
  kubelet 再起動はかえって再試行を増やした。
- 実際には kubelet が古いコンテナを reap して自己解消することがある
  （2026-10-27 の worker5 再起動後も 1,773 件出たが自然に 0 になった）。
  収束を待つのが第一。改善しない場合はノード再起動（I/O が落ち着いてから）。
- `KubeletRuntimeOperationErrors` / `ContainerdLogFailedDeleteTask` も同じ流れで確認する。

### 5. 記録する

対応したら kigawa01/k8s-system の該当 issue（#240 / infra#182）に、
時刻・PSI の値・D 状態のプロセス・発生源・取った処置をコメントする。

### 6. 夜間の Ceph recovery 窓とスロットル（2026-12-29〜 の運用）

Ceph の recovery/backfill は automation で夜間だけ動かしている（`ceph osd set/unset nobackfill`）:

| 時刻 (UTC) | 動作 |
|---|---|
| 15:00 | `ceph osd unset nobackfill`（backfill 再開） |
| 23:00 | `ceph osd set nobackfill`（backfill 停止） |

- backfill 中は worker1 / worker3 / worker5 の PSI io full が 50〜60% に上がることがある
  （remote HDD OSD の commit latency 上昇と RBD の `jbd2/rbd*` 詰まり）。
  `NodeIOPressureHigh` の夜間発火はこの間は**想定内**。Pod 影響（ContainerCreating の増加、
  kubelet ログの `is reserved for` / `failed to delete task`）や 80% 超
  （`NodeIOPressureCritical`）が続く場合のみ対応する。
- スロットル（2026-12-29 設定）: `osd_max_backfills=1`（元 2）、
  `osd_recovery_sleep_hdd=0.1`（元 0.05）。戻すときは元の値に。
- misplaced の推移: 2026-12-28 47.8% → 12-31 37.3% → 2027-01-02 31.9%。
  osd.4 / osd.12 の交換（worker3、承認待ち）が済むと解消が加速する見込み（infra#182）。

## なぜ k8s-system ではなくここか

`kigawa01/k8s-system` の main が別作業で頻繁に force-push（mirror push）され、
マージした監視ルールとタグが削除されたため、監視だけをこの公開リポジトリに置いています。
ArgoCD は `https://github.com/kigawa-net/infra.git` を無認証で取得できます。

ルールを変更するときは、このディレクトリを編集して main にマージしてください。
