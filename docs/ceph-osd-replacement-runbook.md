# Ceph OSD (HDD) 交換ランブック

2026-12-31 時点の調査に基づく。osd.4 (worker3 /dev/sde、ZFM25LBV) と osd.12 (worker3 /dev/sdb、commit latency 522ms 常態) の交換を想定した手順。
`docs/cluster-pressure-runbook.md` と補完関係にある。

## 0. 前提と現状 (2026-12-31 時点)

- worker3 は **CPU requests 121% oversubscribed** (14540m / allocatable 12000m)。drain の受け入れ先として **worker5 uncordon が事実上必須** (worker5 は 32%、worker4 は 85% で余裕僅少)。
- worker3 上には Ceph 中核 (mon-fh / mgr-b / mds-rook-cephfs-b / osd-4,5,12,13,14 / CSI nodeplugin) と **replicas=1 の DB 約 30 個 (PDB なし)** がある → drain 時に各 DB が数分ダウンする。
- PDB は mon/mgr/mds とも maxUnavailable=1 → 1 ノード drain は quorum/services 維持可。
- **容量: ceph-rbd pool 76.92% USED、osd.12 81.29% / osd.9 78.25%** (nearfull は 85%)。osd.12 を out にすると 1.5 TiB が移動し、osd.9 が nearfull に達するリスクあり。

## 1. 事前条件の確認

```bash
# Ceph ツールボックス
TB="kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools --"
$TB ceph -s          # HEALTH_WARN (nobackfill は夜間停止の正常状態)、misplaced 率
$TB ceph osd df      # osd.9 / osd.12 の %USE を確認 (85% 超えは要注意)
$TB ceph config get osd osd_max_backfills   # 2026-12-31 時点で 1
$TB ceph config get osd osd_recovery_sleep_hdd  # 同 0.1
# mongo cleanup (fonsole/mongo-0 の /tmp/one-build-cleanup.log) が完了していること
# 進行中は IO 競合するため完了まで待つ
# worker5 が uncordon できることをユーザーに確認 (drain の受け入れ先)
```

## 2. 交換手順 (必ず 1 OSD ずつ)

1. **osd.4 の PG 完全移動を確認** (reweight=0 のまま data=0 で PGS=0 なら完了済み)
2. **`ceph osd out osd.12`** → misplaced が現在値に上乗せされる (osd.9 の %USE 監視開始)
3. **夜間窓で backfill を進める** (15:00 UTC resume / 23:00 UTC pause の cron automation あり)。
   - `ceph osd df` で **osd.9 の %USE が 85% を超えたら nobackfill 再設定で一時停止**する
   - osd.9 nearfull 時の再開条件: PR 環境整理などで容量が解放された後
4. **worker3 drain**: `kubectl drain k8s-worker3 --ignore-daemonsets --delete-emptydir-data`
   - osd pod は残る (Rook 管理)。Ceph は osd.12 が out なので drain 影響なし
5. **電源オフ → HDD 交換** (osd.4 = sde / osd.12 = sdb)
6. **起動後、旧 OSD を purge**: `$TB ceph osd purge osd.4 --yes-i-really-mean-it` / 同 osd.12
7. **Rook が新デバイスを自動検出**して osd を再作成するのを待つ (`kubectl -n kigawa-system-rook-ceph get pods | grep osd-prepare`)
8. **`kubectl uncordon k8s-worker3`** → nobackfill 解除で backfill 再開
9. **完了確認**: misplaced 0%、osd commit latency が全 OSD で正常化 (osd.12 由来の CephOSDCommitLatencyHigh アラート消滅)

## 3. 監視ポイント

- `ceph_osd_commit_latency_ms` (prometheus): osd.12 は過去 24h 平均 522ms で CephOSDCommitLatencyHigh が firing。交換後に消えることを確認
- `NodeSystemSaturation` / `NodeIOPressureHigh` (worker3): 遅延ディスクによる iowait が交換で解消する
- `ceph df` の rbd pool %USED: 76.92% (2026-12-31)。交換後に osd.9 の偏りが分散されることを確認

## 4. 戻し方 (緊急時)

- backfill の一時停止: `$TB ceph osd set nobackfill` (既存の夜間停止 cron automation と同じ操作)
- 戻す場合: `ceph config set osd osd_max_backfills 2`、`osd_recovery_sleep_hdd 0.05`
- drain 中断: `kubectl uncordon k8s-worker3` で pod が戻る (STS の DB は自動再スケジュールされる)

## 5. 関連資料

- `docs/cluster-pressure-runbook.md` — ノード逼迫の対処
- `hardware/modules/` — ノードの Terraform (osd ディスクのハード構成はここで管理していない、物理作業)
- ArgoCD アプリ: 環境は `kigawa-system-rook-ceph` (Rook) が管理
