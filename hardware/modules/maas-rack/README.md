# maas-rack

MAAS の Rack コントローラー(`maas_version`。既定 3.7)を、host に deb で直接インストールする module(kigawa-net/infra#207、[docs/maas-design.md](../../../docs/maas-design.md))。

- Rack は k8s に載せず、control-plane の **k8s2(DHCP の primary)と k8s4(secondary)** に入れる。k8s1 は、メモリが足りないので入れない。
- **この module は、DHCP を有効にしない。** DHCP の切り替え(スイッチの DHCP を止めて、MAAS の DHCP に一本化)は、LAN 全体に影響するので、別の段階で行う。
- `enabled = false`(既定)では、何も作らない。**1 台ずつ、別の PR で `maas_rack_enabled = true` にする**(マージで、CI が自動 apply する)。

## 導入で起きること(host に対して)

使い捨ての Ubuntu 24.04 で検証した(`files/maas-rack-install.sh`)。

| 項目 | 内容 |
|---|---|
| パッケージ | `ppa:maas/<maas_version>` を追加し、`apt-get install --no-upgrade maas-rack-controller`。約 208 パッケージが入る。**既存パッケージのアップグレードが計画に含まれるときは、中止する** |
| 事前チェック | メモリの空きが `min_available_mb`(既定 2000)未満なら、中止する |
| 時刻同期 | **`systemd-timesyncd` が削除され、`chrony` に置き換わる**(パッケージの依存)。**MAAS の rackd は、登録の際に `chrony.conf` を書き換え、上流の `server` / `pool` を消す**(`/etc/chrony/maas.conf` は、`local stratum 9 orphan` と `allow` だけ。Region の NTP の設定が空のため)。そのため、**`chrony` の起動と、MAAS が書き換えない `/etc/chrony/sources.d/ubuntu-pool.sources`(Ubuntu の pool。導入前と同じ上流)の設置を、最優先**にする(登録などの失敗で、時刻同期が無い状態に、ならないように) |
| bind9 | 入るが、**mask** する(`:53` は kresd が使う) |
| nginx | default サイトを外す(`:80` を空ける)。Rack の HTTP は、別の設定(`/var/lib/maas/http/nginx.conf`) |
| ファイアウォール | **Rack のポートを、LAN の送信元かつ、このホストの LAN のアドレス宛てだけに絞る**(専用の chain `MAAS-RACK`を `INPUT` の先頭から呼ぶ。`ufw` は使わない。systemd の oneshot `maas-rack-firewall.service` で、再起動後も適用)。詳細は、下の「待ち受けの絞り込み」 |
| avahi | disable する |
| DHCP | `maas-dhcpd` / `maas-dhcpd6` は、パッケージの preset で enable になるので、**明示的に disable** する |
| 登録 | `maas-rack register --url <Region の URL>`(**Region 専用の VIP の URL `http://10.0.0.244:5240/MAAS`**。`maas-agent` が、この URL のホストの tcp 5271(Temporal)に接続する。Ingress の URL では、`maas-agent` が `connection refused` で、クラッシュを繰り返す)。**secret は stdin で渡す**(引数に出さない)。**登録済みと判定するのは、`rackd.conf` に同じ URL があり、かつ、共有 secret のファイル(`/var/lib/maas/secret`)があるとき**(URL だけだと、登録が途中で失敗した状態を、見逃す)。登録の失敗では、後続を止めず、最後に失敗として終わる。**`maas-rack register` は `maas-rackd` を停止させる**ので、登録の後に、必ず、起動する |
| サービス | `maas-rackd`・`maas-http`・`maas-proxy`・`maas-syslog`・`maas-agent`・`chrony` を enable / start(`maas-http` 以下は、Region への登録まで起動しない) |

## バージョンの更新(`maas_version`。kigawa-net/infra#317)

- `maas_version` は**必須**(既定値なし)。呼び出し側(`hardware/k8s2`、`hardware/k8s4` の `maas_rack_version`)が、host ごとに明示する。
- **Rack は Region より新しくできない。Region(kigawa-net-k8s の `maas/region.yaml`)を先に上げてから**、`maas_version` を合わせる。
- 上げる理由(3.6 → 3.7): Region を 3.7 に上げたあと、3.6 の Rack は、3.7 の Region が出す Temporal のタスク(`delete-bootresource` など)を処理できず、
  `activity ScheduleToStart timeout` で OS イメージの取り込みが完了しない。
- **DHCP の failover の 2 台は、同時に更新しない。** k8s4(secondary)→ 確認 → k8s2(primary)の順に、別の PR で `maas_rack_version` を上げる(CI は `fail-fast: false` なので、片方が失敗しても、もう片方が進んでしまう)。
  確認: MAAS の `rack-controllers read` で、更新した Rack が新しいバージョンで、`rackd` が running。`maas-dhcpd` が active で、failover が `Both servers normal`。

`files/maas-rack-upgrade.sh` の動作(冪等):
- 入っている Rack が `maas_version` より古ければ、`maas*` / `python3-maas*` だけを `--only-upgrade` で上げる。設定ファイルは現状維持(`--force-confold`)。
  - **計画にパッケージの削除、または maas 系ではないパッケージのアップグレードが含まれたら、中止する**(`UPGRADE_ALLOW_REGEX`)。
  - パッケージが中途半端な状態(`half-configured` など)なら、中止する。下げる方向は中止。未導入ならスキップ。
  - 更新の前に、`/etc/maas` と共有 secret を `/var/log/maas-rack-install/upgrade-before-<日時>/`(0700)にバックアップする。
- **すでに `maas_version` なら、更新はせず、サービスの確認だけ行う**(前回の更新が途中で失敗していたら、ここで失敗する。成功扱いにしない)。
- 確認: `maas-rackd` と `maas-agent` が active(確認だけのときは、止まっていれば 1 回再起動する)。**更新の前に active だった `maas-dhcpd` が、更新の後も active であること**(rackd が起動する)。
  失敗したら、古い PPA は外さず、終了コード 1。成功したら、古い PPA を外す。
- **DHCP(`maas-dhcpd`)を、有効・無効にしない**(rackd が管理する)。`maas-rack-install.sh` も、**初回の導入のとき(`dhcp-disable-pending` マーカーがあるとき)だけ** `maas-dhcpd` を無効化する
  (再 apply で、稼働中の DHCP を止めないため。マーカーは、無効化が済むまで残るので、初回が途中で失敗しても、再実行で無効化される)。

## Wake on LAN(MAAS の電源。kigawa-net/infra#316、#317)

MAAS(3.7.4)には、Wake on LAN の電源ドライバが無い(`amt`・`ipmi`・`redfish`・`webhook`・`manual` など)。BMC の無い自作 PC(k8s-worker5 など)を MAAS から起動できるよう、
**`webhook` 電源ドライバ**で、各 Rack の **127.0.0.1:5290** のサービス(`files/maas-wol-webhook.py`、systemd の `maas-wol-webhook.service`)を呼ぶ。

- `POST /wake?mac=<MAC>`: LAN(`wol_broadcast`。既定は `lan_cidr` の最後のアドレス)にマジックパケット(UDP 9 と 7)を送る。
- `POST /off?mac=<MAC>`: **`Authorization: Bearer <トークン>` が必要**(表が空の構成を除く。#417)。認証が通ったあと、**シャットダウンの表に、その MAC があるときだけ、SSH で対象ノードを shutdown する**(下の「SSH によるシャットダウン」。kigawa-net/infra#416)。表に無い MAC、表が無い・壊れているときは、従来どおり 200 `{"status": "unsupported"}`(何もしない)。
- `GET /status?mac=<MAC>[&ip=<IPv4>]`: ping が通れば `{"status": "running"}`、通らなければ `{"status": "stopped"}`。確かめる IP は、`ip=` と、`dhcpd.leases` にある、その MAC の有効なリース(commissioning 中の DHCP のアドレス)。
  MAAS の `power_on_regex` / `power_off_regex` の既定(`status.*\:.*running` / `stopped`)と合う。
  **`/wake` の直後、`WAKE_GRACE_SEC` 秒(既定 300)は、ping が通らなくても `running` を返す。** MAAS は、電源オンの要求のあと、数十秒だけ、状態が `off` から `on` に変わるのを待つ。
  WoL の機械は、BIOS・PXE・カーネルの起動で、ネットワークに出るまで 1〜3 分かかる。猶予がないと、MAAS が `PowerError: BMC never transitioned from off to on` で、Commission を中止する
  (2026-10-27、k8s-worker5 の Commission で発生)。`/off` を受けると、猶予は終わる。猶予は、サービスのメモリ上(MAAS は、要求と問い合わせを、同じ Rack に出す)。
- 認証が無いので、**ループバックだけで待ち受ける**(スクリプトが、それ以外の `BIND` を拒否)。systemd のサンドボックス(`NoNewPrivileges`・`ProtectSystem=strict`・`CapabilityBoundingSet=CAP_NET_RAW` ほか)。
- `maas-rackd`・`maas-dhcpd`・ファイアウォールには触れない。冪等(ファイルが変わったときだけ再起動。止まっていれば起動)。`wol_webhook_enabled = false` で、入れない。

**MAAS 側の設定(マシンごと。MAAS の DB の設定で、Terraform の対象外)**
```
maas <profile> machine update <system_id> power_type=webhook \
  'power_parameters_power_on_uri=http://localhost:5290/wake?mac=<MAC>' \
  'power_parameters_power_off_uri=http://localhost:5290/off?mac=<MAC>' \
  'power_parameters_power_query_uri=http://localhost:5290/status?mac=<MAC>&ip=<固定の IP>'
```
- **認証トークン(#417)**: 上のコマンドに、`power_parameters_power_token=<トークン>` を加える。トークンは、Rack の `wol_shutdown_auth_token`(Terraform 変数)と同じ値。**トークンを画面や履歴に出さないため**、次の形で、標準入力から読ませる(実行はしない。手順):
  ```
  set +o history                       # シェルの履歴に残さない(bash)
  read -rs -p 'power_token: ' TOKEN; echo
  maas <profile> machine update <system_id> power_type=webhook \
    'power_parameters_power_on_uri=http://localhost:5290/wake?mac=<MAC>' \
    'power_parameters_power_off_uri=http://localhost:5290/off?mac=<MAC>' \
    'power_parameters_power_query_uri=http://localhost:5290/status?mac=<MAC>&ip=<固定の IP>' \
    "power_parameters_power_token=$TOKEN"
  unset TOKEN; set -o history
  ```
  注意: `maas` の引数は、実行中、同じ機のほかのユーザーから `ps` で見える(短い時間)。管理者だけがログインする端末で行う。MAAS は、電源パラメータを DB に保存する(トークンも。MAAS の管理者の画面に出うる)。
- **URL のホストは、`127.0.0.1` ではなく、`localhost`(ホスト名)にする。** MAAS は、BMC の URL のホストが**ループバックの IP**だと、「電源操作を担当するのは、この Region と同じ場所の Rack」とみなして、
  `RackController.get_running_controller()` を呼ぶ。Region を Pod で動かし、Rack を同居させない構成では、これが `RackController matching query does not exist` で例外になり、**UI に `Power error` が出る**。
  ホスト名にすると、BMC は「IP を持たない」扱いになり、**電源の要求が、接続中の全 Rack に送られる**(各 Rack の 127.0.0.1:5290 のサービスが、自分で答える)。2026-10-27 に k8s-worker5 で確認(`query-power-state` が `off`)。
- `power_query_uri` の `ip=` は、固定の IP(例: 192.168.1.150)。commissioning 中の DHCP のアドレスは、`dhcpd.leases` から、サービスが自分で調べる。
- **MAAS の UI の `Power on` は、マシンの状態が `Broken` / `Deployed` / `Deploying` のときだけ**押せる(MAAS の仕様)。`Ready` のマシンは、**Commission** または **Deploy** が、電源を入れて始める(WoL が送られる)。
  `Failed testing` のマシンは、**Override failed testing** で `Ready` にしてから、Commission する。
- WoL だけでは、電源オフはできない(WoL の限界)。BMC の無いノードの電源オフは、**SSH によるシャットダウン**(下の節)で行う。設定していない場合は、手動、または OS から(`shutdown`)。

### SSH によるシャットダウン(`/off`。kigawa-net/infra#416)

BMC の無い k8s-worker5(192.168.1.150)を、MAAS の電源オフ(Power off / Release など)で切れるようにする。**既定は無効**(`wol_shutdown_*` を渡さない限り、`/off` は `unsupported` のまま)。

- **有効化の条件**: `wol_shutdown_targets`・`wol_shutdown_private_key`・`wol_shutdown_known_hosts`・`wol_shutdown_auth_token` の **4 つをそろえて**渡し、`wol_webhook_enabled = true` にしたとき。一部だけだと、plan が precondition で失敗する。
- **表**(Rack の `/etc/maas-wol-webhook/shutdown-targets.json`、0644。`install.sh` が `SHUTDOWN_TARGETS_SRC` から置く): `{"<MAC 小文字コロン区切り>": {"host": "<IPv4>", "user": "maas-shutdown"}}`。鍵は `shutdown.key`(0600)、known_hosts は `known_hosts`(0644)、認証トークンは `auth-token`(0600)。ディレクトリは 0700 root。
- **`/off?mac=<MAC>` の動作**:
  - 表に無い MAC、表が無い・壊れている: 200 `{"status": "unsupported"}`(壊れている場合は、警告を journald に出す)。
  - ping が通らない(停止済み): SSH しない。200 `{"status": "stopped"}`。
  - SSH が成功: 200 `{"status": "stopping"}`。以後も `/status` は、ping が通る間は `running` を返す(MAAS が `stopped` になるまで待つ)。
  - SSH が失敗・タイムアウト(15 秒): 502 `{"error": ...}`(MAAS は Power error として扱う)。ssh の stderr は、HTTP の応答には出さず、journald にだけ出す。
- **ssh の引数**(shell を通さず、リストで渡す): `-F /dev/null -i <鍵> -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=<known_hosts> -o ConnectTimeout=5 -o ServerAliveInterval=5 ... <user>@<host>`。**リモートコマンドは渡さない**(対象ノード側の forced command が、`sudo -n /usr/sbin/shutdown -h now` だけを決める)。host は IPv4、user は `^[a-z_][a-z0-9_-]{0,31}$` で検証し、`-` 始まりは拒否する(オプションの注入を防ぐ)。
- **対象ノード側の受け口**: `hardware/k8s-worker5`(変数 `maas_shutdown_public_key` と `maas_shutdown_allowed_from`。既定は無効)。ユーザー `maas-shutdown`(ログインは公開鍵のみ、パスワードはロック、`/bin/sh`)、`authorized_keys` の `restrict,from="<Rack の IP>",command="/usr/bin/sudo -n /usr/sbin/shutdown -h now" <公開鍵>`、sudoers の 1 行。公開鍵を空に戻すと、ユーザーと sudoers を消す。
- **鍵の作り方**(パスフレーズ無し。BatchMode のため):
  ```
  ssh-keygen -t ed25519 -N '' -f <作業用の場所>/maas-shutdown
  ```
  公開鍵の 1 行を、k8s-worker5 の `maas_shutdown_public_key` に、秘密鍵を Rack 用の `wol_shutdown_private_key` に渡す。**作業用の鍵ファイルは、使い終わったら消す。** 鍵の保管先(OpenBao など)からの取得は、**別 issue**(この module は、変数で受けるだけ)。
- **known_hosts の取り方(ssh-keyscan。実行はしない。手順のみ)**:
  1. 対象ノードのホスト鍵を、信頼できる経路で確かめる: 対象ノードで `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`(フィンガープリント)。
  2. Rack と同じ LAN から取る: `ssh-keyscan -t ed25519 192.168.1.150`。出力の行(`192.168.1.150 ssh-ed25519 AAAA...`)を、`wol_shutdown_known_hosts` に渡す。
  3. 手順 2 の鍵のフィンガープリント(`ssh-keygen -lf -`)が、手順 1 と一致することを確かめてから使う(初回の信頼を、キーのすり替えに任せない)。ホスト鍵が変わるのは、ノードの OS を入れ直したときだけ。
- **Rack の IP(`maas_shutdown_allowed_from`)**: Rack が、ノードへ SSH するときの送信元アドレス(k8s2 なら 192.168.1.20、k8s4 なら 192.168.1.120。LAN 側のアドレス)。`from=` が一致しないと、ログインできない。
- **変更の影響**: `wol_script_hash` / `wol_install_hash`(webhook のスクリプト)が変わると、既存の Rack(k8s2 / k8s4)の `null_resource` は**再作成される**(既存の `triggers` の仕様)。その apply では、Rack の導入・更新の手順も、もう一度走る(いずれも冪等)。計画(plan)で、この置き換えを確認すること。
- **無効にするときの順序(鍵が Rack に残る)**: `wol_webhook_enabled = false` にしても、**既に置いた鍵・表・known_hosts(`/etc/maas-wol-webhook/`)は消えず、サービスも止まらない**(「無効のときは、何もしない」という、このモジュールの既存の仕様)。SSH のシャットダウンをやめるときは、**先に `wol_shutdown_*` を空にして apply**(インストーラが、3 つのファイルを消す)してから、`wol_webhook_enabled` を変える。worker5 側も、`maas_shutdown_public_key` を空にして apply すると、ユーザーと sudoers が消える。
- **実機で未確認(この PR の時点)**:
  1. systemd のサンドボックス(`RestrictAddressFamilies=AF_INET AF_UNIX`、`CapabilityBoundingSet=CAP_NET_RAW`、`ProtectHome=true`、`ReadOnlyPaths=/var/lib/maas <CONF_DIR>`)の下で、`/usr/bin/ssh` が、鍵と known_hosts を読み、接続できるか(`-F /dev/null` と、`UserKnownHostsFile`・`-i` の明示により、`~/.ssh` は読まない想定)。
  2. `shutdown -h now` の後、ssh が終了コード 0 で返るか。接続が先に切れると 255 になりうる。その場合、MAAS は 502(実際は停止している)を受ける。
  3. `from=` の送信元アドレス、`usermod -L` のロックされたアカウントでの公開鍵ログイン(sshd の設定に依存)。
  4. Rack に `openssh-client` があること(Ubuntu server の既定に含まれる想定。`install.sh` は、無ければ中止する)。
  5. worker5 の WoL 復帰(deploy 済みの OS での Wake on LAN)は、見込みだが未実証。
- **認証(`/off`。#417)**:
  - MAAS の webhook 電源ドライバは、`power_token` を `Authorization: Bearer <token>` で送る。Rack は、`AUTH_TOKEN_FILE`(既定 `/etc/maas-wol-webhook/auth-token`、0600 root)のトークンと、**`hmac.compare_digest` で定数時間に比べる**。
  - **表が 1 つでもエントリを持つとき**、`/off` は認証が必須。不一致・無し: **401** `{"error": "unauthorized"}`(ssh しない。WoL の猶予の状態にも触れない)。
  - **表が空**(機能が無効)の構成は、従来どおり認証なしで `unsupported`(既存の運用を壊さない)。
  - **表があるのにトークンが無い・空**: **503**(fail closed。ssh しない。journald に警告)。
  - `/wake` と `/status` は、認証なし(電源を入れる・状態を見るだけ)。
  - トークンの形式: 32 文字以上の `[A-Za-z0-9._~+/=-]`。生成の例: `openssl rand -base64 48 | tr -d '\n'`(生成したものを、Bitwarden などに保管し、`wol_shutdown_auth_token` と、MAAS の `power_token` の両方に使う)。
- **秘密の扱い(#417)**: 秘密(鍵・トークン・sudo パスワード)は、**tmpfs `/dev/shm/maas-wol-secrets`**(0700)へ `file` provisioner で送る。**remote-exec のコマンド文字列には入れない**(プロセス引数・ログに出ない)。sudo には `sudo -S ... < <パスワードのファイル>` で、標準入力から渡す。
  - 共通ヘルパー **`lib/secret-stage.sh`**: `prepare`(最初に実行。前回の残骸を消し、名前のファイルを 0600 の空で作る)、`run -- <cmd>`(root で、置いたファイルの所有者を root にし、コマンドを実行。**終了コードを保って、必ず消す**)、`clean`。
  - 残る穴: (a) 転送の完了から `run` が始まるまでの間、tmpfs 上に、0600 のファイルが ssh ユーザー所有で残る(接続が切れた場合など)。(b) その残骸は、**次の apply の最初の `prepare` で消す**。再起動でも消える(tmpfs)。(c) Terraform の state には秘密を載せない(triggers は sha256 のみ。file の内容は state に残らない)。ただし、変数の値は、apply を実行する環境のメモリと plan ファイルに載る(既存の仕組みと同じ)。(d) root 権限を持つ者は読める。
  - **全モジュールに適用済み(#441)**: 2026-12-02 に、`hardware/` の remote-exec はすべてこの方式(`lib/secret-stage.sh`、または同等のラッパー + 標準入力)になった。`.github/workflows/secret-hygiene.yml` が `echo '<password>' | sudo -S` の再導入を検出する。
- **テスト**: `hardware/modules/maas-rack/test-maas-wol-webhook.sh`(インストーラの 4 つそろい・一部・無効化・トークンの形式、Python の `/off` の認証と各経路)、`hardware/modules/maas-rack/test_maas_wol_webhook.py`、`lib/test-secret-stage.sh`(残骸の掃除、trap での削除、インストーラの ABORT 後の回帰、sudo のパスワードの引用符)、`hardware/k8s-worker5/test-maas-shutdown-target.sh`(受け口の公開鍵・from の検証、sudoers の検証失敗、無効化)。いずれも偽のコマンドを使い、実機には触れない。
- WoL には、対象機の BIOS と NIC の設定(Wake on LAN の有効化)と、S5(停止)でも NIC に給電されることが必要。

## secret の扱い

- 共有 secret は、**Region の `/var/lib/maas/secret` と同じ、32 桁の 16 進数**。Bitwarden の項目 **`maas-rack-shared-secret`**(プロジェクト `infra`)に保管した。ID は、ノードの変数 `maas_secret_bitwarden_id`(値ではなく ID)。
- **kigawa-net-k8s の `maas-secret`(Bitwarden の別の項目。88 文字)は、MAAS の共有 secret ではない**(`maas-rack register` が `Secret could not be decoded: Non-hexadecimal digit found` で失敗する)。取り違えない。
- 値は、ログにも、引数にも出さない(ノードの `main.tf` が `data "external"` で取得し、`sensitive()` で包んで module に渡す)。
- host に置くファイル `/tmp/maas-rack-secret` は、`0600` で作り、導入の成功・失敗にかかわらず、削除する。
- **Region の Pod を作り直しても、secret は変わらない**(MAAS が DB に保管する)。DB を作り直したときは、secret が変わるので、Bitwarden の項目を更新して、Rack を登録し直す。

## 待ち受けの絞り込み(ファイアウォール)

Rack を入れると、次が、ホストの**全アドレス**(API の VIP、LB の VIP、`kube-ipvs0` のサービス IP の数百個を含む)で待ち受ける。control-plane の `INPUT` は `ACCEPT` で、**`ufw` は、サービスは active でも、ファイアウォールは無効**(`ufw status` が inactive)なので、LAN から全部届く。

| ポート | プロセス | 用途 |
|---|---|---|
| udp 69 | rackd(TFTP。全アドレスにバインド) | PXE のブート |
| tcp 5248 | nginx(Rack の HTTP) | ブートイメージ |
| tcp/udp 5247 | rsyslogd | 機械のログ |
| tcp 3128 / 8000 | squid(maas-proxy) | 機械のパッケージの取得 |
| udp 123 | chronyd(MAAS の `maas.conf` の `allow`) | 機械への時刻の配布 |
| tcp 5249 | rackd の内部 HTTP | **nginx(5248)が `localhost:5249` に proxy_pass するだけ**(外には、不要) |

`ufw` を有効にすると、control-plane の既定が変わり危険なので、**専用の chain `MAAS-RACK` だけ**を、`INPUT` の先頭から呼ぶ(`ci-ssh-forward` などと同じ、systemd の oneshot + iptables の方式)。対象は上のポートだけで、SSH、etcd、kube-apiserver などには触れない。

1. `lo` からは許可。
2. **送信元が `lan_cidr`(既定 `192.168.1.0/24`)で、宛先が `lan_address`(このホストの LAN のアドレス。k8s2 は `192.168.1.20`、k8s4 は `192.168.1.120`)のときだけ**許可。
3. それ以外(VIP 宛て、クラスタのサービス IP 宛て、Pod 経由、LAN の外)は DROP。
4. `tcp 5249` は、`lo` 以外すべて DROP。

- **`lan_address` は必須**(`server_ip`(クラスタの LAN のアドレス)とは別)。無いと、Terraform の `precondition` と、導入のスクリプトの両方が、導入を中止する(ファイアウォール無しで、Rack を公開しない)。
- LAN の `192.168.1.0/24` の全ホストに、許可を出す(試験機や、他の端末を含む)。さらに絞るなら、DHCP を MAAS が担う段階で、MAAS が管理するサブネットだけにする。
- **DHCP(udp 67)と、failover(tcp 647 / 7911)の許可を、先に入れてある**(DHCP を、まだ、有効にしないので、待ち受けが無く、実機への影響は無い)。
  - **udp 67**: クライアントのブロードキャスト(送信元 `0.0.0.0:68` → `255.255.255.255:67`)、LAN からのブロードキャスト、LAN から `lan_address` 宛ての unicast(更新)を許可。それ以外(VIP 宛てなど)は DROP。
  - **tcp 647 / 7911**(ISC dhcpd の failover の peer 間と、OMAPI): **`dhcp_peer_address`(もう一方の Rack の LAN のアドレス)から `lan_address` 宛て**だけ許可。k8s2 の相手は `192.168.1.120`、k8s4 の相手は `192.168.1.20`。空なら、許可しない。LAN の他のホストには、許可しない。
  - 使い捨ての Ubuntu 24.04 の本物の `iptables` で、相手の Rack からだけ 647 / 7911 に届き、LAN の一般ホストと LAN 外は遮断されること、udp 67 の unicast とブロードキャストが通ること、VIP 役のアドレス宛てと LAN 外は遮断されることを確認した。
  - DHCP の切り替えの手順は、[docs/maas-dhcp-cutover.md](../../../docs/maas-dhcp-cutover.md)。
- 止める・戻す: `systemctl stop maas-rack-firewall`(`remove` で chain を消す)。
- **検証**: 偽の `iptables` によるテスト(ルールの内容、冪等性、`remove`)と、**使い捨ての Ubuntu 24.04 の本物の `iptables`** で、LAN からは LAN のアドレス宛てだけ届き、VIP 役のアドレス宛て、LAN 外、`5249`(`lo` 以外)は遮断され、対象外のポートは通ることを確認した(tcp と udp)。

## 失敗したとき・戻すとき

- 導入の途中で失敗すると、パッケージが中途半端な状態で残る。**自動では戻さない。** host で `/var/lib/maas-rack-module/maas-rack-rollback.sh` を、root で実行する。
  - 導入前のスナップショットとの差分だけを purge する(`autoremove` は使わない)。`systemd-timesyncd` を再インストールして戻し、nginx の default サイトと PPA も、元に戻す。
  - 検証では、導入前と同じパッケージ数、ポート、enabled なユニットに戻った。

## 未検証(コンテナでは、確認できないこと)

- ホストの AppArmor のプロファイル(dhcpd、squid、rackd、nginx、rsyslogd)。**`maas-syslog` は、Region(worker4)で、ホストの rsyslogd のプロファイルに拒否された**(Rack でも起きうる)。
- **Region の RPC(tcp 5250〜5253)が、Rack から届くこと**が前提。Region の Pod は、PID 1 の環境変数 `container=docker` が無いと、`/rpc/` に loopback だけを広告する(kigawa-net-k8s#401)。Rack は、Pod の IP(Flannel の `172.16.x.x`)の 5250〜5253 に直接 TCP で接続する(k8s のノードから届く)。
- `chrony` への切り替えで、host の時刻が飛ばないか。
- k8s4 の nginx は、標準の default サイトだけで、他の用途は無い(確認済み)。

## テスト

```bash
bash hardware/modules/maas-rack/test-maas-rack.sh          # install / rollback / firewall
bash hardware/modules/maas-rack/test-maas-rack-upgrade.sh  # upgrade(偽の apt-get / systemctl)
bash hardware/modules/maas-rack/test-maas-rack-shim.sh     # shim(3.7.4 の Rack の回避)
bash hardware/modules/maas-rack/test-maas-wol-webhook.sh   # WoL の webhook(インストーラ + Python の単体テスト)
python3 -I hardware/modules/maas-rack/test_maas_wol_webhook.py   # webhook の単体テスト(/off の SSH の経路を含む。偽の ssh を使う)
bash hardware/k8s-worker5/test-maas-shutdown-target.sh    # worker5 の shutdown の受け口(偽のユーザー管理コマンド・visudo)
bash lib/test-secret-stage.sh                              # 秘密の一時置き場所(tmpfs)の掃除と、sudo のパスワードの引用符(偽の sudo)
```

`maas-rack-upgrade.sh` は、使い捨ての systemd 付き Ubuntu 24.04 コンテナで、実際の apt を使い、3.6.6 → 3.7.4 の更新を検証済み(2026-10-24)。
計画の形式(`Inst maas-rack-controller [旧] (新 …)`)が合い、9 パッケージ(すべて `maas-*` / `python3-maas-*`)が上がり、削除は 0。コンテナは Region に未登録のため、`maas-agent` が active にならず、終了コード 1(想定どおり。本番の Rack は登録済み)。
**未検証: 実機(k8s2 / k8s4)での更新。** DHCP の failover の間の挙動は、k8s4 を先に更新して確認する。

偽の `systemctl` / `apt-get` / `maas-rack` などで、`files/maas-rack-install.sh` を、使い捨てのディレクトリで検証する(実機の `/etc` には書かない)。secret が、引数・出力に出ないことも確認する。
