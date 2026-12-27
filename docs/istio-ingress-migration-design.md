# 本番 ingress の Istio 1.32 (Gateway API) 移行設計

2026-12-25 実施。HAProxy Ingress (10.0.0.240, `system/inuyama-ingress`) を
Istio 1.32.2 の Gateway API Gateway (istiod + Gateway/Envoy のみ、sidecar/ambient なし) へ移行する。

## 構成

- 前提: k8s 1.35.12、Gateway API v1.6.1 CRD (Istio 1.32 が対応)
- マニフェスト管理: `kigawa01/k8s-system` リポジトリ `istio/`、ArgoCD Application `istio`
  - `istio-operator.yaml` (リポジトリ直下): `istioctl manifest generate -f istio-operator.yaml -o istio/manifests/istio-1.32.2.yaml` で生成
  - profile=minimal: istiod のみ (2 replica)。IstioOperator は ArgoCD 同期対象外に置く
  - `istio/gateway-api-crds/standard-install.yaml`: Gateway API v1.6.1
  - `istio/gateway/gateway.yml`: Gateway API `Gateway` `system/inuyama`
    - istiod の自動デプロイモデルで `Deployment/inuyama-istio` と `Service/inuyama-istio` が生成される
    - `gateway-options.yml` (parametersRef ConfigMap): Service を ClusterIP に固定(VIP を勝手に取らない)、replicas=2
    - listener: `http` (80, 全ホスト)、`https-kigawa-wildcard` (`*.kigawa.net` → `system/wildcard-tls`)、
      `https-kigawa-apex` (`kigawa.net`)、`https-onemc-wildcard` (`*.onemc.world` → wildcard-tls fallback)、
      `https-cdn-onemc` (`cdn.onemc.world` → `onemc-rpgcore/cdn-onemc-world-tls`)、
      `https-user-pixelsia` (`user.pixelsia.net` → `keycloak/keycloak-tls`)、
      `https-shifutomo-{dev,stg}`、`https-fusha-task-{dev,stg}`
    - 他 namespace の Secret 参照は `istio/gateway/referencegrants.yml`
    - TLS 設定がある Ingress (13 ホスト) の HTTP(80)→HTTPS(443) 302 リダイレクトは、
      port 80 の hostname 特化 listener + `RequestRedirect` HTTPRoute (`http-redirect-routes.yml`) で再現
  - `istio/sync/` (route-sync コントローラ): 全 namespace の `Ingress` を正として HTTPRoute を 15 秒ごとに同期する
    Deployment (`istio-system/inuyama-route-sync`)。移行時に生成した静的 `istio/routes/` は削除し、このコントローラが管理する
    - 管理対象は label `app.kigawa.net/managed-by: inuyama-sync` の HTTPRoute (`system` namespace は静的 redirect 用のため対象外)
    - 各 HTTPRoute は該当 HTTPS listener と (リダイレクト対象外なら) `http` listener に `sectionName` で明示的に紐づける
    - 重複 host+path は HAProxy で実際に応答している方を採用 (`reconcile.py` の固定マップ)
      - `fomage-stg.kigawa.net` → `kigawa-net-fomage-stg/fomage-svc` (旧 `kigawa-net-fonsole` は未採用)
      - `keruta-dev.kigawa.net` → `keruta-dev-admin-svc` (`ktcl-front` は Endpoints なし)
      - `codingcraft-dev.kigawa.net` → 同一 backend (`frontend:80`) をマージ
    - backend `Service` が存在しない stale Ingress `default/codingcraft-prod-backend-ingress` は skip (HAProxy も 404 を返していた)。所有リポジトリが無いことを確認し 2026-12-25 に削除済み
    - ExternalName の `proxmox-service` は backend を `proxmox-external` (selector なし Service + 手動 EndpointSlice) に差し替え
    - 移行手順: shadow モードで desired 118 件が静的 HTTPRoute と spec 完全一致を確認 → ArgoCD の prune を一時停止 →
      静的 routes 削除 + `SYNC_MODE=active` → コントローラが所有権を引き継ぎ (label `inuyama-sync`、ArgoCD の tracking annotation 除去) → prune を戻す
    - 新規ホストは当面 Ingress を追加すれば自動で HTTPRoute が作られる (新しいドメインや TLS リダイレクト対象ホストは Gateway/静的 redirect の追加が必要)
  - `istio/gateway/proxmox-external.yml`: `proxmox-service` は ExternalName のため Istio Gateway で cluster が
    作られない。selector なし Service + 手動 EndpointSlice (192.168.1.40:8006) を `system-proxmox` に用意して参照
  - `istio/gateway/destinationrules.yml`:
    - HAProxy で `haproxy.org/server-ssl: "true"` だった 8 backend への TLS origination (insecureSkipVerify)
      (argocd-server, keycloak-service, openbao, rook-ceph-mgr-dashboard, kubernetes-dashboard,
      softether-svc, virt-api, proxmox-external)
    - baton の session affinity (`BATONPOD` cookie の consistentHash。Envoy が Set-Cookie することを確認済み)
  - `kigawa-net-k8s` PR #331: `kigawa-net-kivra-dev/kivra-netpol-haproxy` に Istio Gateway Pod
    (`system` namespace、`gateway.networking.k8s.io/gateway-name: inuyama`) からの 8080 許可を追加
    (Calico NetworkPolicy が HAProxy Pod のみ許可していたため)

## VIP の切り替え

- カナリア: `system/inuyama-ingress-canary` (LoadBalancer, 10.0.0.246) を Gateway Pod に向けて検証
- 本番: `system/inuyama-ingress` (LoadBalancer, 10.0.0.240) の selector と targetPort を
  `hardware/k8s4/main.tf` の `inuyama-gateway-services` で切り替える
  - selector: `gateway.networking.k8s.io/gateway-name: inuyama` + `app.kigawa.net/component: inuyama-gateway`
  - targetPort: `http`/`https` (HAProxy の 8080/8443) → `80`/`443` (Istio Gateway)
  - ionos haproxy (`mode tcp`) は変更しない (VIP 10.0.0.240:443 のまま)
- HAProxy Ingress の撤去 (2026-12-25): 本番切替と検証後に `system/haproxy/haproxy-helm.yml` (ArgoCD Application `haproxy`) を削除し、
  HAProxy の Deployment/Service(10.0.0.58)/ConfigMap/ServiceAccount/ClusterRole(Binding)/IngressClass を撤去した
  (`system/wildcard-tls` の Certificate/Issuer は Istio Gateway が使うため `system/wildcard-tls/` に存置)。
  Ingress リソース自体は route-sync の入力として残している
- ロールバック: `k8s-system` の HAProxy 撤去コミットを revert して HAProxy を戻し、
  `hardware/k8s4/main.tf` の `inuyama-gateway-services` の selector を HAProxy
  (`app.kubernetes.io/instance: haproxy`, `app.kubernetes.io/name: kubernetes-ingress`) に、
  targetPort を `http`/`https` に戻して apply する

## 検証(カナリア 10.0.0.246 vs 10.0.0.240)

- 116 ホスト全てで HTTPS の応答コード一致 (2026-12-25 時点)
- パスベース: harbor /v2/・admin /health /mcp・exkes /health・kivra-dev /mcp /api/agent/
  /.well-known/oauth-protected-resource・mcp-argocd /authorize /token・lipl /api・nextcloud / が一致
- HTTP(80): TLS 対象 13 ホストは 302 → HTTPS、その他は一致
- TLS 証明書: `*.kigawa.net` → wildcard-tls、cdn.onemc.world / shifutomo / fusha / user.pixelsia.net は専用 cert
  (既存 HAProxy と同じ)
- proxmox.kigawa.net は 200 (EndpointSlice 経由 + TLS origination)
