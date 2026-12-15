# クラスタ逼迫時の対処ランンブック

2026-12-08 の緊急安定化で実際に使用・検証した手順。
DiskPressure 連鎖 (Pending 増 → housekeeping 自身も Pending → 悪化) への対処を記録する。

## 1. 状況把握 (読み取りのみ)

```bash
CTX=prod
# 圧迫ノードの特定
kubectl --context $CTX get nodes -o json | python3 -c "
import json,sys
for n in json.load(sys.stdin)['items']:
  c={x['type']:x['status'] for x in n['status'].get('conditions',[])}
  print(n['metadata']['name'],'Disk='+c.get('DiskPressure','?'),'Mem='+c.get('MemoryPressure','?'))
"
kubectl --context $CTX top nodes
# Pending の内訳 (30分以上滞留が慢性化の目安)
kubectl --context $CTX get pods -A --field-selector=status.phase=Pending --no-headers | wc -l
# スケジューラの言い分 (代表的な Pending pod で確認)
kubectl --context $CTX describe pod -n <ns> <pending-pod> | grep FailedScheduling | tail -n 2
```

## 2. ディスク逼迫の原因特定 (SSH)

kubelet の stats (`/stats/summary`) は pod 使用量しか見えない。
pod 合計が数百MBなのにディスク逼迫している場合、ホスト側の消費を疑う。

```bash
# worker4 (root 77G)。鍵は ~/.ssh/main/id_rsa
ssh -i ~/.ssh/main/id_rsa kigawa@192.168.1.121 \
  "df -h / | tail -1; du -x -d 1 /var 2>/dev/null | sort -rn | head"
# worker1 (root 61G)。鍵は ~/.ssh/key/id_ed25519、IP 注意 (192.168.3.105)
ssh -i ~/.ssh/key/id_ed25519 kigawa@192.168.3.105 \
  "df -h / | tail -1; du -x -d 2 /var/cache 2>/dev/null | sort -rn | head"
# worker3 (要 passwordless sudo あり)。鍵は ~/.ssh/key/id_ed25519
ssh -i ~/.ssh/key/id_ed25519 kigawa@192.168.1.130 "sudo -n true && echo sudo-ok"
# worker4/worker1/worker5 の sudo はパスワード必須 (手持ちでは不可)
```

実績 (2026-12-08): `/var/cache/onemc-worlds` に孤児コピー。
dev-minecraft の hostPath (`subPathExpr $(POD_NAMESPACE)`) は Pod 移動・
namespace 削除で残骸が残る。マウント中 pod が別ノードなら即削除可:

```bash
kubectl --context prod get pods -A -o json | python3 -c "
import json,sys
for p in json.load(sys.stdin)['items']:
  for v in p['spec'].get('volumes',[]) or []:
    hp=(v.get('hostPath') or {}).get('path','')
    if 'onemc' in hp:
      print(p['metadata']['namespace']+'/'+p['metadata']['name'],
            'node='+str(p['spec'].get('nodeName')),'path='+hp)
"
```

注意: initContainer コメントに「PR環境削除時は手動削除」と文書化済み。
恒久対策は kigawa01/k8s-system#328 (孤児の自動GC DaemonSet)。

## 3. 緊急削除 (sudo 不可時の使い捨て privileged pod)

DiskPressure 下では通常の pod が admission で弾かれる。
`priorityClassName: system-node-critical` の使い捨て pod で hostPath を掃除する。
使用後は即削除すること。toleration は DiskPressure の NoSchedule のみ。

```bash
kubectl --context prod run cache-cleanup-w4 --image=busybox:1.36 --restart=Never --overrides='{"spec":{"priorityClassName":"system-node-critical","nodeSelector":{"kubernetes.io/hostname":"k8s-worker4"},"tolerations":[{"key":"node.kubernetes.io/disk-pressure","operator":"Exists","effect":"NoSchedule"}],"hostPID":true,"containers":[{"name":"c","image":"busybox:1.36","command":["chroot","/host","sh","-c","rm -rf /var/cache/onemc-worlds/<孤児名>; df -h / | tail -1"],"securityContext":{"privileged":true},"volumeMounts":[{"mountPath":"/host","name":"host"}]}],"volumes":[{"name":"host","hostPath":{"path":"/"}}]}}'
kubectl --context prod logs cache-cleanup-w4   # 使用量と空きを確認
kubectl --context prod delete pod cache-cleanup-w4
```

実績: worker4 43G・worker1 14G を削除し、両ノードの DiskPressure が解消。

## 4. pod 数上限 (110/ノード) の緩和

DaoMonSet 約20 + ワークロードで worker3/worker5 が上限到達することがある。
kubelet 設定は手動管理 (IaC なし)。worker3 のみ passwordless sudo があり、
2026-12-08 に 110 → 150 へ変更済み。

```bash
ssh -i ~/.ssh/key/id_ed25519 kigawa@192.168.1.130 <<'EOF'
sudo cp /var/lib/kubelet/config.yaml /var/lib/kubelet/config.yaml.bak.$(date +%F)
echo 'maxPods: 150' | sudo tee -a /var/lib/kubelet/config.yaml
sudo python3 -c "import yaml; print(yaml.safe_load(open('/var/lib/kubelet/config.yaml'))['maxPods'])"
sudo systemctl restart kubelet   # 実行中コンテナは維持される
EOF
kubectl --context prod get node k8s-worker3 -o jsonpath='{.status.allocatable.pods}'
```

戻し方: `.bak` を戻して `systemctl restart kubelet`。
他ノードは sudo パスワードが必要なため未実施。要 IaC 化。

## 5. KVM デバイス消失時の復旧

`devices.kubevirt.io/kvm` が allocatable 0 の場合、virt-handler の
device plugin が停止している。virt-handler pod の再起動で復旧する
(実行中 VMI がないことを確認してから)。

```bash
kubectl --context prod logs -n system-kubevirt <virt-handler> | grep -i "device plugin started"
kubectl --context prod delete pod -n system-kubevirt <virt-handler>  # DaemonSet が再作成
kubectl --context prod describe node k8s-worker3 | grep kvm
```

## 6. CephFS マウント不良 (permission denied) の回復

kubelet が `failed to stat .../mount: permission denied` で
CreateContainerError を繰り返す場合、stale bind の可能性が高い。
当該 PVC の VolumeAttachment 削除 → pod 削除の順で detach/attach を回す。

```bash
kubectl --context prod get volumeattachment | grep <pvc-uid>
kubectl --context prod delete volumeattachment <name>  # 再作成されるのを確認
kubectl --context prod delete pod -n <ns> <pod>        # 再スケジュールで再マウント
```

実績 (2026-12-08): dev mc-server が worker4 で復旧。

## 7. CPU 暴走 pod の初動

`top` で特定し、即削除 (再作成は controller に任せる)。
再発時は requests/limits 追加の PR を起案する。

```bash
timeout 30 ssh -i <key> <user>@<host> "ps -eo pid,comm,%cpu --sort=-%cpu | head"
kubectl --context prod delete pod -n <ns> <pod>
```

実績: fomage が 1000% CPU で worker5 を NotReady 化。削除で load 350→52。
恒久対策は kigawa-net/kigawa-net-k8s#922 (limits 追加)。
