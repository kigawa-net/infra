# platform/backup

ArgoCD Application `forgejo-backup-verify`（namespace `argocd`）が
このディレクトリを `revision: main` / `path: platform/backup` で監視し、
`kigawa-system-rook-ceph` namespace に CronJob を適用します。

## forgejo-backup-verify

毎月 1 日 05:00 UTC に、Forgejo/step-ca のオフサイトバックアップ(R2/restic)を
**実際に復元して検証**する自動ジョブ。

1. `restic check --read-data-subset=2%`（リポジトリ整合性 + 実データ 2% を読む）
2. 最新スナップショットから step-ca のイメージ(1GiB)を復元
3. 復元サイズが 1GB 以上であること（復元失敗の検出）

失敗すると Job が失敗し、`forgejo-backup-*` の監視アラートで通知されます。

手動実行:

```sh
kubectl -n kigawa-system-rook-ceph create job --from=cronjob/forgejo-backup-verify verify-manual
```

復元の手順全体（ローカル RBD / R2 restic の両方）は
`kigawa-net/infra` の `docs/forgejo-restore.md` を参照。
