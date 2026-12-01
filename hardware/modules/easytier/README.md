# easytier モジュール

ノードへ [EasyTier](https://github.com/EasyTier/EasyTier) を導入し、systemd サービス `easytier.service` として起動する。
設計は `docs/network-vpn-architecture-design.md` §4.1。既存の WireGuard・FRR・BGP には触れない(Overlay `10.250.0.0/24` 上で完結する)。

## 使い方

```hcl
module "easytier" {
  source           = "../modules/easytier"
  host             = var.host
  ssh_user         = var.ssh_user
  ssh_private_key  = local.ssh_key
  sudo_password    = local.sudo_password
  easytier_version = "2.6.4"        # 採用バージョン(docs/network-vpn-architecture-design.md §4.1)
  easytier_sha256  = "<自分で計算した zip の SHA-256>"
  network_name     = "kigawa-net"
  network_secret   = local.easytier_network_secret   # bws_get_value で取得する。credential 認証のエッジでは null + credential_secret を渡す
  secure_mode_enabled = false # 全 peer の準備後、移行手順に沿って有効化
  # credential_secret = local.easytier_credential_secret # credential 認証のエッジのみ(bws の easytier-credential-<ノード名>)。ハブと同時指定は不可
  # credential_file = "/etc/easytier/credentials.json" # credential 発行管理ノード(bao-02)のみ。network_secret を持つハブでのみ指定可
  overlay_address  = "10.250.0.11/24"
  peers            = ["tcp://<ServerCheap>:11010", "tcp://<IONOS>:11010"]  # 公開ノードを 2 台以上
}
```

組み込み済み(2026-10-29 時点の `easytier_enabled` の既定): ionos・bao-02・bao-03・k8s4・k8s1・k8s2 はすべて true。採用バージョンは v2.6.4。Relay 切替と Direct への復帰の実測は未実施(`docs/easytier-relay-test.md`)。新しいノードに組み込む前に、Secret を Bitwarden に登録すること。

## 動作

- zip をダウンロードし、`easytier_sha256` と照合する。一致しなければ何も入れずに失敗する。
- 同じバージョンが入っていれば、ダウンロードを省いて設定だけ更新する。
- 設定は `/etc/easytier/easytier.toml`(ディレクトリ 0700、ファイル 0600)。Secret はプロセスの引数にも unit にも出さない。
- `secure_mode_enabled` を有効にすると Secure Mode のみ切り替える。EasyTier 2.6.0 以降が必要で、旧 peer と混在したまま個別適用しない。
- ハブ(`network_secret` あり)とエッジ(`network_secret = null` + `credential_secret` あり)を区別する。両方の同時指定は validation で拒否し、secure かつ両方なし(旧 #503 の形)も拒否する。`credential_secret` は secure 無効時の指定も拒否する(置いただけで credential モードに反転し overlay が分断されるため)。
- エッジの自分の認証は `/etc/easytier/credential.env` の `ET_CREDENTIAL` で行う(unit の `EnvironmentFile`、0600)。TOML の `[secure_mode]` に秘密鍵だけ書いても公開鍵の導出が行われず handshake が失敗するため、TOML には鍵を書かない。Secret はプロセスの引数・unit・state(ハッシュのみ)に出さない。
- ハブの鍵生成も TOML だけでは行われない(`local private key is not set` で全接続が落ちる。#503 と同形)。`secure_mode_enabled = true` のとき setup.sh が unit に `Environment=ET_SECURE_MODE=true` を書き、起動時に `process_secure_mode_cfg` を通す。値は true/false のみ。
- 発行管理ノードで `credential_file` を指定すると、短期 credential の発行状態を指定ファイルに永続化する。ファイルは `/etc/easytier` の 0700 ディレクトリ内に置く。`credential_file` は `network_secret` を持つハブでのみ指定可(エッジの認証情報と発行 DB の混同防止)。

## テスト

```bash
bash hardware/modules/easytier/test-easytier-setup.sh   # 偽の curl / systemctl を使うオフラインテスト
```
