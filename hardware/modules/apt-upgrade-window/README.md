# apt-upgrade-window

手動 Unseal 運用中の bao-02 / bao-03 が、OS の自動更新によって同時に再起動して Sealed になるのを避ける。既定の実行時刻は bao-02 が 03:00、bao-03 が 09:00 UTC で、それぞれ最大 30 分のランダム遅延を加える。

`/etc/systemd/system/apt-daily-upgrade.timer.d/90-openbao-window.conf` に drop-in を配置する。空の `OnCalendar=` で既定のスケジュールを消してから、新しい日次時刻を設定する。時刻はホストのローカルタイムとして解釈されるため、両ホストのタイムゾーンが UTC であることを前提とする。

設定の反映時は、先に `apt-daily-upgrade.timer` を止めてから drop-in を置き、`daemon-reload` の後に最終実行 stamp を現在時刻へ更新してから起動する。`daemon-reload` は新しいカレンダーを即座に評価するため、止める前に設定を置くと、逃した実行として更新がその場で始まりうる。stamp の更新は `Persistent=true` による再開時の繰り越しを防ぐ。この手順は OpenBao の再起動を指示せず、OpenBao の設定、データ、Unseal 鍵を保持する。

| 変数 | 型 | 既定値 | 説明 |
| --- | --- | --- | --- |
| `host` | string | 必須 | SSH 接続先 |
| `ssh_user` | string | 必須 | SSH ユーザー |
| `ssh_private_key` | string (sensitive) | 必須 | SSH 秘密鍵 |
| `sudo_password` | string (sensitive) | 必須 | リモート実行時の sudo パスワード |
| `upgrade_time_utc` | string | 必須 | 日次実行時刻。24 時間制の `HH:MM` |
| `randomized_delay` | string | `30m` | 最大遅延。数字に `s`、`min`、`m`、`h` のいずれかを付ける |

## 検証

リポジトリのルートからオフラインテストを実行する。

```bash
bash hardware/modules/apt-upgrade-window/test-apt-upgrade-window.sh
```

適用後は各ホストで `systemctl cat apt-daily-upgrade.timer` と `systemctl list-timers apt-daily-upgrade.timer --no-pager` を確認し、drop-in と次の実行予定を照合する。

## 適用範囲

bao-01 は Kubernetes の Pod なので対象外。ホストの再起動や kubelet / containerd の再起動による Sealed は引き続き起こりうる。自動更新で各ノードが再起動した場合も手動 Unseal が必要で、次のノードの更新までに復旧しなければクォーラムを失いうる。恒久対策は Auto Unseal。

適用時点で実行中の更新は継続する(タイマーを止めても、走っている `apt-daily-upgrade.service` は止めない)。
