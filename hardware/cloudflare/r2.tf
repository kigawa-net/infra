resource "cloudflare_r2_bucket" "kaft" {
  account_id = var.account_id
  name       = "kaft"
  location   = "apac"
}

resource "cloudflare_r2_bucket" "kaft_stg" {
  account_id = var.account_id
  name       = "kaft-stg"
  location   = "apac"
}

resource "cloudflare_r2_bucket" "kaft_dev" {
  account_id = var.account_id
  name       = "kaft-dev"
  location   = "apac"
}

# etcd の定期スナップショットの保存先 (issue #189)。クラスターの外に置く。
# スナップショットは、Secret を含むため、age の公開鍵で暗号化してから置く。
# 書き込み用の R2 トークンは、このバケット限定(Object Read & Write)で、Cloudflare のダッシュボードで作る。
# 保持期間の管理は、cloudflare プロバイダ v4 に R2 のライフサイクルのリソースが無いため、
# バックアップのスクリプトが、アップロード後に古いものを削除する。
resource "cloudflare_r2_bucket" "etcd_backup" {
  account_id = var.account_id
  name       = "etcd-backup"
  location   = "apac"
}

# Fortis KV の日次ダンプを、クラスタ外(R2)へ複製する (kigawa-net-k8s fortis/fortis-backup-cronjob)。
# in-cluster RGW 複製は同一 Ceph のためサイト障害に弱い。保持はライフサイクルで 90 日。
resource "cloudflare_r2_bucket" "fortis_backup" {
  account_id = var.account_id
  name       = "fortis-backup"
  location   = "apac"
}

# 日次ダンプは7世代で十分。RGW 側 (fortis-expire-90d) と同じ 90 日で消す。
# (age は秒。90 日 = 7776000)
resource "cloudflare_r2_bucket_lifecycle" "fortis_backup" {
  account_id  = var.account_id
  bucket_name = cloudflare_r2_bucket.fortis_backup.name

  rules = [
    {
      id      = "expire-90d"
      enabled = true
      conditions = {
        prefix = ""
      }
      delete_objects_transition = {
        condition = {
          type    = "Age"
          max_age = 7776000
        }
      }
    },
  ]
}
