# needrestart-exclude

APT の自動更新時に needrestart が指定された systemd unit を再起動するのを防ぎます。2026-11-27 に bao-02 で unattended-upgrades が libexpat1 を更新した後、needrestart が `openbao.service` を再起動し、OpenBao が Sealed になりました。

`/etc/needrestart` があるホストでは、`override_rc` に unit 名の完全一致パターンと値 `0` を設定した `/etc/needrestart/conf.d/90-needrestart-exclude.conf` を配置します。Perl で一時ファイルを読み込めた場合に置き換え、失敗した場合は既存の設定を保持します。ディレクトリが無いホストではステージ済みファイルを削除して終了します。

| 変数 | 型 | 用途 |
| --- | --- | --- |
| `host` | `string` | SSH 接続先 |
| `ssh_user` | `string` | SSH ユーザー |
| `ssh_private_key` | `string`（機密） | SSH 秘密鍵の内容 |
| `sudo_password` | `string`（機密） | sudo 用パスワード |
| `units` | `list(string)` | 除外する unit 名。1 件以上。英数字と `@._-` を使用可能 |

## 検証

リポジトリのルートで `bash hardware/modules/needrestart-exclude/test-needrestart-exclude.sh` を実行します。Terraform と Perl を使い、設定の描画、未導入時の処理、配置と権限、構文エラー時の既存ファイルの保持をオフラインで確認します。配置時のログには検証の結果と対象 unit の設定行が出ます。

## 適用範囲

設定が制御するのは needrestart による指定 unit の自動再起動です。ホストの再起動、kubelet や containerd の更新・再起動、カーネル更新は対象外です。OpenBao の再起動後は引き続き手動 Unseal が必要です。OpenBao が使用中の共有ライブラリは、プロセスを計画的に再起動するまで旧版のまま残ることがあります。適用時に needrestart が未導入だったホストへ後から導入する場合は、このモジュールのプロビジョナーを再実行する必要があります。
