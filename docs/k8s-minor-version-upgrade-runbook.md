# Kubernetes マイナーバージョンアップグレード手順

kigawa-net/infra#158(1.29→1.30アップグレード)で実際に使用・検証した手順。
次回以降のマイナーバージョンアップグレード(例: 1.30→1.31)でも同じ流れを
踏襲できるよう、実行順序・コマンド・遭遇した問題と回避策を記録する。

## 前提

- kubeadmのversion skew policyに従い、**1 minorずつ**段階アップグレードする
  (1.29→1.31のような2ホップ同時アップグレードは行わない)
- 実行前に対象control-planeでetcdスナップショットを取得しておく
  (`/var/lib/etcd/pre-upgrade-backup.db` のようなhostPath上に保存し、
  ホスト再起動後も残るようにする)
- apt repoファイル(`/etc/apt/sources.list.d/kubernetes.list`)と
  `kubeadm`/`kubelet`/`kubectl`の`apt-mark hold`状態を事前に確認する

## 実行順序

**control-plane → worker** の順。control-planeは1台目のみ
`kubeadm upgrade apply`、2台目以降は`kubeadm upgrade node`。

workerは、既往症・役割を考慮して優先度を決める。今回(1.29→1.30)は
`worker3 → worker5 → worker1 → worker4`の順で実施した
(worker4は慢性的な過負荷のため最後・かつ要注意、worker1はSSH不安定の既往)。

## 基本手順(1ノードあたり)

```bash
ssh <node>

# 1. apt repoを対象バージョンへ切り替え
sudo sed -i 's|/core:/stable:/vX.YY/|/core:/stable:/vX.ZZ/|' /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update

# 2. kubeadmのみ先に上げる
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm='X.ZZ.W-1.1'
sudo apt-mark hold kubeadm
kubeadm version

# 3. プラン確認(必ず目視確認してから次へ)
sudo kubeadm upgrade plan

# 4. 適用: 1台目(cluster全体で最初のcontrol-plane)のみ apply、それ以外は node
sudo kubeadm upgrade apply vX.ZZ.W   # 1台目のcontrol-planeのみ
# sudo kubeadm upgrade node          # 2台目以降のcontrol-plane、および全worker

# 5. kubelet / kubectl を上げてから再起動
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet='X.ZZ.W-1.1' kubectl='X.ZZ.W-1.1'
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet

exit
```

drain/uncordonはbest practiceだが、hostPathで特定ノードに固定される
コンポーネント(下記「発見した既知の落とし穴」参照)がある場合はスキップし、
kubelet再起動のみで済ませる判断もあり得る。

**各ノード完了後の確認**: `kubectl get nodes` で対象ノードが目的バージョン
かつ `Ready` になっていることを確認してから次のノードへ進む。

## 発見した既知の落とし穴(1.29→1.30実施時)

### kubeadmの5分タイムアウトによる自動ロールバック

`kubeadm upgrade apply`/`upgrade node`は新しいstatic pod manifest
(kube-apiserver.yaml等)を書き込んだ後、pod hashの変化を最大5分待つ。
ディスクI/O競合等でこの5分を超えると**自動的に旧manifestへロールバック**
される。この安全機構を止めるには、"Moved new manifest to..."ログが出た
直後にkubeadmプロセス自体をkillし、kubelet自身の(無制限の)タイムライン
で処理を完了させるしかない。

### kubeadmのetcdバックアップ蓄積によるディスク逼迫

`kubeadm upgrade apply`/`upgrade node`は実行の度に無条件で
`/etc/kubernetes/tmp/kubeadm-backup-etcd-<timestamp>/`(約2GB)への
etcdバックアップを試みる。自動削除されないため、リトライを繰り返すと
15GB程度のrootディスクではすぐに埋まる。定期的な手動クリーンアップが
必要。

### kubeletのephemeral-storage eviction manager loop

`df`上は空き容量があるように見えても、kubelet内部の
ephemeral-storage会計により継続的なeviction試行(約10秒間隔)が発生し、
コンテナ再起動を妨げることがある。`/var/lib/kubelet/config.yaml`に
明示的な`evictionHard`しきい値を追加してkubeletを再起動すると止まる。
**作業完了後は必ずデフォルトへ戻すこと**(将来の本当のディスク逼迫を
隠してしまうため)。

### containerdのstale reservationバグ

過負荷ノードでcontainerdのコンテナ/サンドボックス名前予約が
スタックすることがある(`"failed to reserve container name ... is
reserved for <hash>"`)。`kubectl delete pod <name> --force
--grace-period=0`で完全に新しいPod UID/名前を強制することで解消する。
過負荷が収まっていない場合は複数回発生することがある。

### Rook-Cephのmon hostPathピン留め

hostPathでmonのデータディレクトリを持つRook-Cephクラスタでは、
Operatorが該当monのDeploymentに`nodeSelector`
(`kubernetes.io/hostname: <node>`)を設定し、常に同じノードへ再配置
されるようにしている。このノードをcordon/drainすると、monが
Pendingになりquorumが劣化し、OSDのPodDisruptionBudgetがcluster全体の
evictionをブロックしてしまう。対象ノードでは**cordon/drainを行わず、
kubelet再起動のみ**で済ませるのが安全(全Pod瞬間的に再起動されるが、
再スケジュール先を探さずに元のノードへ戻る)。
`kubectl get deploy -n <rook-ns> -l app=rook-ceph-mon -o
jsonpath='{...nodeSelector...}'`で事前に該当有無を確認すること。

### worker で apt repo ファイルが無い場合

2026-12-19、k8s-worker4 を 1.29.15 → 1.30.14 に上げた際、
`/etc/apt/sources.list.d/kubernetes.list` が存在せず、代わりに
`kubernetes.list.distUpgrade`（中身は v1.29 向け）が残っている状態だった。
apt は `.distUpgrade` を読まないので、**repo ファイルを作り直してから
`apt-get update` しないと候補が 1.30 を返さない**。

```bash
printf 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.30/deb/ /\n' \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
apt-cache policy kubelet   # Candidate が目的バージョンか確認
```

`apt-mark hold` が外れていることも確認する（worker では hold が無く、
`unhold` がエラーになるだけで害はない）。

### worker では `kubeadm upgrade plan` が使えない

worker には `/etc/kubernetes/admin.conf` が無いため `kubeadm upgrade plan` は
`couldn't create a Kubernetes client from file` で失敗する。**これは想定どおり**で、
worker は `kubeadm upgrade node` を直接実行する。実行結果は
`[upgrade] The configuration for this node was successfully updated!` で終わり、
control plane と違って etcd バックアップは作られない（`kubeadm-backup-etcd-*` が 0 件）。

### kubelet 再起動は worker の Pod を殺さない

2026-12-19 の worker4 で、`systemctl restart kubelet` 前後で
Running Pod が 71 件 → 71 件と変化なし、Node Ready は約 20 秒で復帰した。
hostPath 固定が無いノードでも drain は不要と判断できる根拠になる
（ただし control plane の static Pod は別。上記の Rook mon 固定も参照）。

### control-plane の版ずれで kubelet が全 Pod を起動できなくなる(1.31 実施時に発生)

**1台目の control-plane だけを先に上げると発生する。** kubelet 1.31 の Service informer は
Service を `spec.clusterIP` フィールドセレクタで list するが、**まだ 1.30 のままの apiserver は
このセレクタを拒否する**(`only "metadata.name", "metadata.namespace"`)。

その結果、**当該ノードの全 Pod が次のように起動できなくなる**:

```
CreateContainerConfigError: services have not yet been read at least once, cannot construct envvars
```

canal、kube-proxy、metallb speaker、csi-nfs、node-exporter など、**Service 環境変数を持つ
コンポーネントすべて**が該当する。Node 自体は `Ready` のままなので、ノードの異常と見分けにくい。

**回避策**: control-plane の 3 台を**途切れずに、その場で** `kubeadm upgrade node` して揃える。
揃えば数秒〜数分で自解消する。worker だけを先に上げても同じ問題は起きない(worker に apiserver が無いため)。

### worker の kubelet 再起動で containerd がハングし、Ceph が一時的に劣化する(1.31 実施時に発生)

worker の `systemctl restart kubelet` 直後に、**同じノードの containerd が
`/run/containerd/containerd.sock: connection refused` で応答しなくなる**ことがあった
(kubelet は動いているが PLEG が全て失敗、ノードは NotReady)。

このときノード上の Ceph OSD と mon が down し、**degraded が 48%、`pg inactive` まで**
発生した(mon quorum が 2/3 に落ちることもある)。

**対処**: `systemctl restart containerd` で復旧する(約 3 分で OSD と mon quorum が戻る)。
復旧後、`ceph status` で `osds: N up` と quorum が揃うのを確認してから次のノードへ進む。
**OSD が落ちたまま次のノードを上げない**こと。

### kubeadm upgrade apply / upgrade node は `-y` が無いと止まる

対話プロンプト `[y/N]` で `won't proceed; the user didn't answer` となり、何もされない。
必ず `kubeadm upgrade apply -y <version>` と書く。

### kubeadm upgrade node の直後は、kubelet の再起動が別途必要

`kubeadm upgrade node` は kubelet 設定と manifest まで更新するが、**パッケージのインストールと
`systemctl restart kubelet` は手動**。忘れると古い kubelet が動き続ける。

### etcdctl は env が設定されていない(明示指定が必要)

このクラスタの etcd static pod には `ETCDCTL_*` の env が無い。`kubectl exec etcd-<node> -- etcdctl ...`
だけでは `error reading server preface: connection reset by peer` になる。次のように明示する:

```
kubectl -n kube-system exec -c etcd etcd-k8s1 -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  endpoint health --cluster -w table
```

スナップショット取得も同様。保存先は hostPath の `/var/lib/etcd/` を指定するとホストに残る。

## 完了後の作業

- `kubectl get nodes -o wide` で全ノードが目的バージョン & `Ready`
- etcd cluster health確認(`etcdctl endpoint health --cluster -w table`)
- kube-vip / Flannel / BGP(FRR: `vtysh -c 'show bgp ipv4 unicast summary'`)/ WireGuardが正常か確認
  (VIPを保持しているcontrol-planeを再起動する際はfailover先を確認)
- `hardware/*/variables.tf`の`k8s_version`デフォルト値を更新するPR作成
- 本docsの内容を更新(新たな落とし穴が見つかった場合は追記)

## ロールバック手順

control-plane 1台が起動不能になった場合、残りのetcdメンバーでクラスタは
継続動作するはずなので、まず問題のノードを切り離して調査する。完全復旧
不能な場合は、正常な1台から取得したetcdスナップショットを使い、
[kubeadmの災害復旧手順](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/#restoring-an-etcd-cluster)
に従ってetcdクラスタを再構築する。
