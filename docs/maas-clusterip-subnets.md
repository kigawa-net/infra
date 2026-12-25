# MAAS にたまる ClusterIP の /32 サブネット(k8s ノードを Rack にしている場合)

## 起きていること(2026-12-25 に確認)

- k8s2・k8s4 は kube-proxy の IPVS モードで、`kube-ipvs0` に Service の ClusterIP と LoadBalancer の IP がすべて載っている(各 355 アドレス)。
- Rack の `maas-rackd` が起動すると、Region は Rack の interface を取り込む。`kube-ipvs0` も `physical` として登録され、既存のサブネットに属さないアドレスごとに、**/32 のサブネットが、その interface の VLAN に自動で作られる**。`maas-agent` の再起動では、これは起きない。
- 2026-10-21 から 12-25 までに、`192.168.1.0/24` を載せた VLAN(VLAN id 10、DHCP 有効)に `10.96.0.0/12`(Service の CIDR)の /32 が **388 個**たまり、k8s2 の `kube-ipvs0` には sticky IP が 350 件載っていた。

## 影響

- MAAS は、DHCP を有効にした VLAN に属するサブネットを、すべて `dhcpd.conf` に書く。k8s4 の `dhcpd.conf` は 890 KB・27,466 行になった(動かない `subnet 10.x.x.x netmask 255.255.255.255` が 389 個)。
- 設定の生成(`maasserver/dhcp.py` の `generate_dhcp_configuration()`)は、サブネットごとに SQL を 5 回ほど出す。**SQL 1,975 回で 3.7〜3.9 秒**かかる。
- Region の内部 API(`maascommon/apiclient.py` の `unix_client`)は、ここを **5 秒(httpx の既定)**で打ち切り、500 を返す。
- Agent は、先に動いている `dhcpd.conf` を消してから、新しい設定を取りに行く。**取り方が失敗すると、DHCP は止まったまま**になり、Agent の再起動でしか再試行しない。
- DB を再起動した直後(キャッシュが冷たい間)は 5 秒を超える。2026-12-25 14:45〜14:52 UTC に、LAN の DHCP が約 7 分止まった(DHCP 設定の変更がきっかけ)。12-23 からの 2 日半の停止の一因でもある。

## 対処(2026-12-25 15:07 UTC に実施。削除はしていない)

1. fabric `k8s-clusterip`(dhcp_on=false の untagged VLAN、VLAN id 15)を用意した。
2. VLAN 10 にあった /32 を、Region の `maas-region shell` から `Subnet.objects.filter(id__in=...).update(vlan=...)` で一括で移した。`queryset.update()` は保存の signal を出さないので、動いている `dhcpd` には触れない。
3. k8s4 の `maas-agent` を再起動して、設定を取り直した。**生成は 0.1〜0.3 秒、SQL 35 回、6〜13 KB**になった。

副面として、次が起きた。機能への影響は、確認できていない。

- k8s2 の `maas-rackd` を再起動したところ、k8s2 の `kube-ipvs0` は VLAN 15 に入り、そのあとにできた service の /32 も VLAN 15 にできた。VLAN 10 には戻っていない。
- `10.0.0.0/24` も、`kube-ipvs0` に載った LoadBalancer のアドレスに引きずられて、VLAN 15 に移った。VLAN 10 の DHCP 設定は `192.168.1.0/24` だけになった(`next-server 192.168.1.120`、host 5 件、pool 2 つ)。
- 物理 NIC(k8s2 の `enp0s31f6`、k8s4 の `ens18`)の VLAN は 10 のまま。DHCP を出す Rack が VLAN 10 にいることに、変わりはない。

## 確認の方法

- `maas-postgres-0` の psql で、VLAN 10 に ClusterIP の /32 が無いこと(0 件)。
  ```
  select vlan_id, count(*) from maasserver_subnet
   where cidr::text ~ '^10\.(9[6-9]|1[01][0-9])\.' group by 1;
  ```
- k8s4 で、`wc -c /var/lib/maas/dhcpd.conf` が 10 KB 程度、`grep -c "^ *subnet " /var/lib/maas/dhcpd.conf` が 1 であること。
- Region の pod で、`journalctl -u maas-apiserver` を見て、`agents/syrhfq/services/dhcp/config` の `elapsed_time_seconds` が 1 秒未満であること。
- LAN の別のノードから、macvlan で DHCP DISCOVER を出して、`192.168.1.120` からの OFFER を受け取ること(router と DNS は `192.168.1.1`、リースは 86400 秒)。

## 残る作業(判断が要る)

- **根本的な後片付け**: /32 のサブネットと、`kube-ipvs0` の sticky IP(約 355 件)を消して、Service の CIDR `10.96.0.0/12` のサブネットを 1 個、VLAN 15 に作る。こうすると、あとで service が増えても、サブネットは増えない。/32 が残っている間は、重複して作れない。**消す前に承認が要る**。別の方法は、kube-proxy を iptables モードにすること(`kube-ipvs0` が無くなる)。
- Rack が報告する interface から `kube-ipvs0` を除外する方法は、未調査。
- DHCP の secondary rack(k8s2)を有効にするか。両方の Rack の `maas-rack-firewall.service` が、tcp 647/7911 を相互に許可していることは確認した。設定の生成は速くなったが、failover の相手が止まったときの挙動は、未検証。
- DHCP が止まったことを検知する監視。
