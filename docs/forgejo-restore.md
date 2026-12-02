# Forgejo / step-ca のバックアップと復元

2026-12-02 時点。関連: `docs/forgejo-oidc-ssh.md`、`docs/forgejo-design.md` §8。

## バックアップ構成

| 対象 | ローカル | オフサイト |
|---|---|---|
| step-ca (`data-step-ca-0`, 1GiB) | RBD snapshot `backup-YYYYMMDD` | restic |
| Forgejo (`data-forgejo-0`, 20GiB) | RBD snapshot `backup-YYYYMMDD` | restic |
| Forgejo PostgreSQL (`data-forgejo-postgres-0`, 10GiB) | RBD snapshot `backup-YYYYMMDD` | restic |

- CronJob `forgejo-backup`(`kigawa-system-rook-ceph`、毎日 03:00)。マニフェストは
  `kigawa01/k8s-system` の `rook/backup/`。
- ローカル RBD スナップショットは 14 世代、restic は daily 7 / weekly 4 を保持。
- restic repo: `s3:https://e9f30fd43ef4cc3d46050e34dad5c811.r2.cloudflarestorage.com/infra/forgejo-restic`
- Secret `forgejo-backup`(namespace `kigawa-system-rook-ceph`):
  `RESTIC_PASSWORD`, `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `RESTIC_REPOSITORY`,
  `AWS_DEFAULT_REGION`。
- `RESTIC_PASSWORD` は `~/.step/forgejo-restic-password` と Secret に保存している。
  **失うと restic の復元ができない**。BWS にも退避済み(2026-12-02):
  - `forgejo-restic-password`
  - `forgejo-stepca-ca-password`
  - `forgejo-stepca-oidc-client-secret`

  プロジェクトは BWS の既存 secret `eb5eb0e8-2a4a-4398-a756-b37000d87d64` と同じ
  (`3f39dcb2-4e04-4c80-bcc4-b3e100e4e27a`)。OpenBao への退避は未実施。

対象イメージ(`ceph-rbd`):

| 用途 | image |
|---|---|
| step-ca | `csi-vol-ea703f4a-dcbd-4a1d-b76f-ad7fc1a89c37` |
| Forgejo | `csi-vol-64ae4978-766e-4d0f-a206-ec1f2ae0bf84` |
| PostgreSQL | `csi-vol-b96411f6-41d0-4345-91a4-ef6e04bed67e` |

## ローカル RBD スナップショットからの復元

1. 対象の StatefulSet を 0 にする(`kubectl scale`。ArgoCD の auto-sync と競合する場合は
   一時的に止める)。
2. Ceph の toolbox などから:
   ```sh
   rbd snap ls ceph-rbd/<image>
   rbd snap rollback ceph-rbd/<image>@backup-YYYYMMDD
   ```
3. StatefulSet を 1 に戻す。

PostgreSQL はクラッシュコンシステントなスナップショットなので、起動後に WAL から回復する。
CA は `step-ca-secrets` の CA パスワードがなければ復号できない。

## オフサイト(restic)からの復元

1. restic と R2 の認証情報があるマシンで:
   ```sh
   export RESTIC_REPOSITORY='s3:https://e9f30fd43ef4cc3d46050e34dad5c811.r2.cloudflarestorage.com/infra/forgejo-restic'
   export RESTIC_PASSWORD='...'
   export AWS_ACCESS_KEY_ID='...'
   export AWS_SECRET_ACCESS_KEY='...'
   export AWS_DEFAULT_REGION=auto
   restic snapshots
   restic restore latest --target /tmp/forgejo-restore
   ```
2. イメージを新しい RBD image に戻す:
   ```sh
   rbd import /tmp/forgejo-restore/export/backup-YYYYMMDD/csi-vol-....img ceph-rbd/<new-image>
   ```
3. 新 image を指す PV/PVC を作る(または StatefulSet を止めて既存 PV の
   `volumeAttributes.imageName` / `volumeHandle` を差し替える)。
4. CA の場合は Secret `step-ca-secrets` の CA パスワードも必要。Secret と etcd の
   バックアップ(`docs/etcd-backup-restore.md`)を別途確保する。

## 復元テストの実績

2026-12-02 に両経路を検証済み。

- ローカル: `backup-20261202` スナップショットからリストアした CA で
  `step certificate fingerprint` が稼働中の CA と一致。
- R2: restic snapshot `d1390072`(31GiB、R2 保存 6.1GiB)から `/export` にリストアし、
  `rbd import` → 静的 PV/PVC でマウント → CA root fingerprint 一致
  (`4e342ad8849dc7440c505541e72226380c0d33f2b4e3b64cce0be7e51a4dd6d5`)。

## 注意

- R2 の `infra` バケットは Terraform state と共用している。バックアップ専用バケットへの
  移行を推奨する。
- restic の `--prune` は R2 上で時間がかかる。初回は 31GiB 程度の転送になる。
- リストアは必ず検証環境で一度実施して手順を確認する。
