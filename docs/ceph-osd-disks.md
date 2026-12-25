# Ceph の OSD とディスクの対応 (2026-12-25 時点)

Rook のクラスタ (`kigawa-system-rook-ceph`) の RBD が慢性的に遅い (日中の fsync が 1.6 秒まで悪化する日がある) 原因を、2026-12-25 に OSD のディスク単位で調べた記録。

**結論: 遅い OSD の大半はディスクそのもの。** SMR の HDD、DRAM-less / QLC の SSD、そして故障しかけの 1 台。worker3 と worker5 は物理機 (AHCI に実ディスク) で、Proxmox の VM は worker1 だけ。「Proxmox のバッキングストレージ」が絡むのは worker1 の 3 枚だけ。

## OSD とディスクの対応

対応は各 OSD の pod で `ceph-volume lvm list --format json` を実行して確認した。遅延は `ceph osd perf` の commit 待ち (ms)。

| OSD | ノード | デバイス | ディスク | 種別 | 状況 (2026-12-25) |
| --- | --- | --- | --- | --- | --- |
| osd.0 | worker1 (VM) | sdb (3.5 TiB) | QEMU HARDDISK | HDD 相当 | 遅い (156〜309 ms)。crush weight を半減 (3.52 → 1.76) 済み。primary-affinity 0 |
| osd.2 | worker1 (VM) | sdc (900 GiB) | QEMU HARDDISK | SSD 相当 | 速い (3〜4 ms) |
| osd.9 | worker1 (VM) | sdd (1.8 TiB) | QEMU HARDDISK | HDD 相当 | 遅い (266〜640 ms)。primary-affinity 0 |
| osd.10 | worker1 (VM) | sde (1.86 TiB) | QEMU HARDDISK | HDD 相当 | 遅い (628〜668 ms)。ディスクの read await は一時 400 ms 超。primary-affinity 0 |
| osd.4 | worker3 | sde | Seagate ST2000DM005 (**SMR**) | HDD | **故障しかけ**: 通算 50,665 時間、Current_Pending_Sector 16 / Offline_Uncorrectable 16、直近 5 日で ATA エラー 2 件。**2026-12-25 17:57 UTC に `out`** (交換まで) |
| osd.5 | worker3 | sda | WDC WD20EZRZ | HDD (CMR) | 83〜84 ms 程度。SMART 正常 (通算 31,014 時間) |
| osd.12 | worker3 | sdb | TOSHIBA DT02ABA200 | HDD (CMR) | SMART 正常 (通算 31,382 時間) だが飽和気味 (587〜694 ms)。primary-affinity 0 |
| osd.13 | worker3 | sdc | Samsung SSD 860 QVO 1TB | SSD (**QLC**) | 遅い op の警告あり (141〜194 ms)。**SSD tier の実体の 1 台** |
| osd.14 | worker3 | sdd | Seagate ST2000DM005 (**SMR**) | HDD | 遅い (159〜335 ms)。weight を半減 (1.82 → 0.91) 済み。primary-affinity 0 |
| osd.1 | worker5 | sdd | TOSHIBA MG03ACA200 | HDD (CMR, 7200 rpm) | 通算 49,033 時間。**write cache だけ無効になっていた** (ほかの disk は write back)。2026-12-25 18:10 UTC に `hdparm -W1` で有効化し、commit 待ちは 61 ms → 1〜5 ms になった |
| osd.3 | worker5 | sdc | WDC WD40EZAX 4TB (**SMR**) | HDD | **crush weight が最大 (3.64)** でデータが一番乗っている (52〜117 ms) |
| osd.11 | worker5 | sda | Crucial BX500 2TB | SSD (**DRAM-less**) | **2026-12-25 時点で最も遅い** (commit 1,679 ms)。Ceph が「DB device (BlueFS) の read が止まった」と報告。**SSD tier の実体の 1 台**。使用率 74.8% でクラスタ内で最も高い |

- worker5 の OS ディスク (Crucial MX500。OSD では無い) は `UDMA_CRC_Error_Count` が 886。SATA ケーブルか接続を疑う (再送で OS ディスクの IO が遅くなる)。
- worker1 の `sdb` / `sdd` / `sde` は、同じ VM の `sdc` が 1 ms で応答するのに対し、起動以来の平均 await が 30〜55 ms、観測中も 52〜416 ms。バックエンドの datastore が `sdc` と違つていると考えられる。
- `osd.1` の write cache が無効になっていた原因は特定していない。電源断のあとに無効になるドライブがある。

## 遅さの構造

- pool は **size 2 / min_size 1** (`ceph-rbd`、CephFS)。レプリカが 2 なので、**遅い方の OSD が必ず書き込みの ACK を引き伸ばす**。primary-affinity で読み込みの担当を外しても、書き込みは変わらない。
- SMR (Shingled Magnetic Recording) はランダム書き込みで帯の再書き込みが起き、Ceph のようなワークロードでは数百 ms 〜秒単位で遅れる。DRAM-less / QLC の SSD も SLC キャッシュが尽きたあとに停止するような遅延 (stall) が出る。
- Ceph 側はそれに合わせて絞り込んである (次の節)。絞り込みを緩めてもディスクが追いつかない。

## SSD tier の実体

StorageClass `rook-ceph-rbd-ssd` (pool `ssd-rbd`) と CephFS の metadata pool は、crush rule が `default~ssd` で、**SSD class の 2 台だけ**に置かれる。pool `ssd-rbd` は size 2 の 32 PG がすべて `[11,13]` か `[13,11]`。書き込みは必ずこの 2 台の遅い方 (osd.13 の QLC、または止まっている osd.11) を待つ。

2026-12-25 18:21〜18:30 UTC に、この pool の volume (`baton-cache-repl` の MariaDB 3 台) で 4KB の fsync を測った結果:

| 状況 | fsync の待ち |
| --- | --- |
| 落ち着いている時間帯 | p50 60 ms、p90 330 ms、max 545 ms (osd.13 の commit latency 66〜163 ms が下限) |
| 止まっている時間帯 | 平均 2.5〜5.6 秒、最大 8.9 秒 |

止まる時間帯の主因は、HDD tier の pool (`ceph-rbd`、CephFS の data pool、RGW) の crush rule が class を絞っていなかったこと。SSD 2 台にも HDD tier の PG が置かれ (`ceph-rbd` は 128 中 28 PG、CephFS の data pool は 256 中 63 PG、`rgw.buckets.data` は 32 中 9 PG)、夜間の backfill (15:00 UTC 再開) の source になっていた。

MariaDB operator の agent (`mariadb-operator`) の probe は **固定 3 秒** で接続し、primary では `SHOW MASTER STATUS` を実行する。binlog の fsync (`sync_binlog=1`) が 3 秒を超えると probe が 500 を返し、primary の readiness が外れて Service の endpoint が空になり、`baton` の新規接続が拒否される。agent の error は 15 時以降 23〜56 件/時 (それ以前は 3 件/時以下)。probe の `timeoutSeconds` を上げても agent 内部の 3 秒は変わらない。

**対処** (k8s-system PR #94、2026-12-25 18:40 UTC に merge): Rook の CR (`rook/ceph-rbd.yml`、`rook/cephfs.yml`、`rook/ceph-object-store.yml`) に `deviceClass` と `enableCrushUpdates: true` を指定した。HDD tier は `hdd`、CephFS の metadata pool は `ssd`。Rook v1.19.12 の `updatePoolCrushRule` が `<pool>_host_hdd` の crush rule (`take default class hdd`) を作り、SSD OSD を含む PG の data は夜間の backfill で HDD に移る。`ceph osd pool set crush_rule` で手動で変えても、operator の reconcile で戻るので CR で指定する。

**教訓: crush rule を class 付きに変えると、mapping がほぼ全部組み替わる。** 旧 rule は `take default` (bucket id -1)、新 rule は `take default~hdd` (bucket id -2) で、CRUSH の hash の入力が変わるため。SSD OSD を含む PG (約 1 TiB) だけが動くと見込んでいたが、実際は `ceph-rbd` が 128 中 122 PG (4.12 TiB)、CephFS の data pool が 256 中 237 PG (2.69 TiB) の acting set が変わり、**移す data は 6.81 TiB** (misplaced 20.3% → 60.7%) になった。夜間窓の 25〜49 MiB/s では 6 晚以上かかる。class を切り替える前に `ceph osd crush rule dump` で `take` の item (bucket id) が同じかを確認し、変わるなら全 PG の組み替えを見込む。

**戻し方**: operator は CR から `enableCrushUpdates` を消しても rule を戻さない。旧 rule (pool 名と同じ名前) は残っているので `ceph osd pool set <pool> crush_rule <pool>` で手動で戻してから PR #94 を revert する。戻すと mapping が再び組み替わる。

**残る問題**: SSD tier の 2 台が低価格 SSD (DRAM-less と QLC) であることは変わらない。fsync の下限は 60〜160 ms のまま。DB 用の tier として使うなら、enterprise SSD / NVMe を足すか、DB を Ceph の外 (node の local disk) に置くかの判断が要る。

## Ceph 側の既存の設定 (2026-12-25)

| 項目 | 値 | 意図 |
| --- | --- | --- |
| `osd_max_backfills` | 2 | |
| `osd_recovery_max_active` | 3 | |
| `osd_recovery_sleep_hdd` | 0.05 | HDD の recovery を 1 op ごとに 50 ms 止める |
| `osd_max_scrubs` / `osd_scrub_sleep` | 1 / 3 秒 | scrub を実質 1 本、chunk ごとに 3 秒止める |
| `osd_scrub_begin_hour` / `osd_scrub_end_hour` | 16 / 23 (UTC) | scrub は JST 1〜8 時だけ |
| `osd_scrub_during_recovery` | false | |
| `target_max_misplaced_ratio` (mgr) | 0.05 | |

- **backfill は夜間窓だけ**で進める (15:00 UTC に resume、23:00 UTC に pause。日中は `nobackfill` flag)。実体は OpenCode の automation と `~/.local/bin/ceph-backfill-window.sh`。
- 遅い OSD は crush weight を半減し (`osd.0` は 3.52 → 1.76、`osd.4` / `osd.14` は 1.82 → 0.91)、primary-affinity を 0 にしてある (`osd.0` / `osd.4` / `osd.9` / `osd.10` / `osd.12` / `osd.14`)。size 2 のため両方のレプリカが primary-affinity 0 の PG もあるが、Ceph はどちらかを primary にするだけで害は無い。
- scrub は上記の絞り込みのため、deep scrub の遅延 (50 PG 超) が常態化している。backfill が落ち着いたあとに `osd_max_scrubs` を 2、`osd_scrub_sleep` を 1 秒に緩める余地がある。
- `HEALTH_WARN` は `BLUESTORE_SLOW_OP_ALERT` (osd.0 / 4 / 9 / 11 / 13 / 14) と scrub の遅延。

## 対応の状態と、残っている判断

1. **osd.4 は交換する** (weight は戻さない)。`out` のまま backfill で約 1.2 TiB が移りきったら、pod とディスクを外す。
2. SMR の `osd.3` / `osd.14` と、DRAM-less / QLC の `osd.11` / `osd.13` を OSD から外すか、冷間用の pool に移すか。特に `osd.11` は書き込みの尾を引っ張っている。
3. worker5 の OS ディスクの SATA ケーブルを確認する。
4. `osd.1` の write cache がまた無効になったら戻す: `cat /sys/block/sdd/queue/write_cache` が `write through` なら `hdparm -W1 /dev/sdd`。
5. worker1 の `sdb` / `sdd` / `sde` を `sdc` と同じ datastore へ移す (Proxmox 側)。
6. scrub の絞り込みを緩める (backfill 完了後)。
7. SSD tier (`ssd-rbd`) に置く DB (MAAS の PostgreSQL、`baton-cache-repl` の MariaDB) を、低価格 SSD 2 台の上に置き続けるか。実測は「SSD tier の実体」の節。

## 調べ方

```bash
# 遅い OSD の commit 待ち (ms)。数百 ms が続く OSD がボトルネック
kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph osd perf
kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph osd df
kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph health detail

# OSD とディスクの対応 (OSD の pod で。type が block のものの devices)
kubectl -n kigawa-system-rook-ceph exec <rook-ceph-osd-N-...> -c osd -- ceph-volume lvm list --format json

# ディスクの待ち時間 (sudo 不要)。/proc/diskstats を 10 秒ほど隔てて 2 回読み、
# 起動以来の平均 await と、その間の await / util を出す。

# SMART (node に smartctl が無いので、使い捨ての privileged pod で。終わったら pod を消す)
kubectl run smartctl-<node> --image=alpine:3.20 --restart=Never --privileged \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"<node>"}}}' \
  --command -- sh -c 'apk add --no-cache smartmontools && for d in /dev/sd[a-z]; do [ -e "$d" ] && smartctl -i -H -A -l error "$d"; done'
```

- VM (worker1) の仮想ディスクでは SMART は意味が無い。実ディスクは Proxmox 側で見る。
- smartctl は `Seagate BarraCuda 3.5 (SMR)` のように Model Family に SMR と出す。WD は型番で判断する。

```bash
# pool の crush rule と、どの class の OSD に置かれるか
kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph osd crush rule dump <rule>   # "item_name": "default~ssd" なら class 指定あり
kubectl -n kigawa-system-rook-ceph exec deploy/rook-ceph-tools -- ceph osd tree                     # CLASS の列
# Rook の CR に deviceClass が無いと、operator の reconcile で rule が戻る。CR で指定する
kubectl get cephblockpool,cephfilesystem,cephobjectstore -n kigawa-system-rook-ceph -o yaml | grep -nE 'deviceClass|enableCrushUpdates|failureDomain'

# volume の fsync の待ち時間 (DB の pod で。4KB の一時ファイルを作ってすぐ消す)
kubectl exec -n <ns> <pod> -- sh -c 'f=<data-dir>/.fsync-test.tmp; for n in 1 2 3 4 5; do s=$(date +%s%N); dd if=/dev/zero of=$f bs=4096 count=1 conv=fsync 2>/dev/null; e=$(date +%s%N); echo "$(( (e - s) / 1000000 ))ms"; done; rm -f $f'
```
