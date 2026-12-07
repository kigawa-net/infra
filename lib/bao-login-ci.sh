#!/usr/bin/env bash
# GitHub Actions の OIDC トークンで OpenBao にログインし、後続ステップに
# VAULT_TOKEN を渡す(Workload Identity Federation。静的トークンを使わない)。
#
# 設計: docs/bitwarden-to-openbao-migration.md §7.2
#
# - audience は platform/openbao-config の jwt_audience(既定 bao.kigawa.net)と一致させる。
#   IaC 側は role の bound_audiences にこれを設定している。
# - 取得したトークンは ::add-mask:: してから GITHUB_ENV に書く(ログには出さない)。
# - 併用期間(SECRET_BACKEND=bao-first)はログイン失敗でも WARN で続行する。
#   bws へのフォールバックは lib/secret-get.sh が担う。
# - 既定の bws では、OpenBao へのログインを試みさない
#   (bao が止まっていても CI が通る)。
set -euo pipefail

warn() { echo "WARNING: $*" >&2; }
die()  { echo "ERROR: $*" >&2; exit 1; }

BACKEND="${SECRET_BACKEND:-bws}"

# 既定(bws)では何もしない(設計 T6 受け入れ条件 (a))。
if [ "$BACKEND" = "bws" ]; then
  echo "SECRET_BACKEND=bws のため OpenBao へのログインを省略します"
  exit 0
fi

# bao-first のときはログイン失敗でも続行する(設計 §7.2)。bao のみは必須。
required=0
[ "$BACKEND" = "bao" ] && required=1

# 先に到達性を確かめる(後段の : "${VAR:?}" で止まるのを避けるため、この順序にする)。
if [ -z "${BAO_ADDR:-}" ]; then
  if [ "$required" -eq 1 ]; then
    echo "ERROR: SECRET_BACKEND=bao ですが BAO_ADDR が未設定です" >&2
    exit 1
  fi
  echo "WARNING: BAO_ADDR が未設定のため OpenBao へのログインを省略します(bws で継続します)" >&2
  exit 0
fi

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?ACTIONS_ID_TOKEN_REQUEST_URL is not set}"
: "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:?ACTIONS_ID_TOKEN_REQUEST_TOKEN is not set}"

command -v bao >/dev/null 2>&1 || {
  [ "$required" -eq 1 ] && die "bao CLI が見つかりません" || { warn "bao CLI が見つからないためログインを省略します(bws で継続)"; exit 0; }
}
command -v jq  >/dev/null 2>&1 || die "jq が見つかりません"
command -v curl >/dev/null 2>&1 || die "curl が見つかりません"

JWT_AUDIENCE="${JWT_AUDIENCE:-bao.kigawa.net}"
BAO_CI_ROLE="${BAO_CI_ROLE:-infra-main}"

fail_or_warn() { # fail_or_warn <message>
  if [ "$required" -eq 1 ]; then
    die "$1"
  fi
  warn "$1(bws で継続します)"
  exit 0
}

# 1. GitHub の IDトークンを取得(audience は IaC の jwt_audience と一致させる)。
oidc=$(curl -sSf \
  -H "Authorization: Bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${JWT_AUDIENCE}" 2>/dev/null | jq -r '.value // empty') \
  || fail_or_warn "IDトークンの取得に失敗しました"
if [ -z "$oidc" ]; then
  fail_or_warn "IDトークンが空でした"
fi
echo "::add-mask::${oidc}"

# 2. OpenBao の JWT auth で、repository + ref に紐づくロールのトークンを発行する。
#    IaC 側の bound_claims が repository / ref を固定している。
token=$(printf '%s' "$oidc" | bao write -field=token "auth/jwt-github/login" "role=${BAO_CI_ROLE}" jwt=- 2>/dev/null) \
  || fail_or_warn "OpenBao へのログインに失敗しました(role=${BAO_CI_ROLE})"
if [ -z "$token" ]; then
  fail_or_warn "OpenBao からトークンが得られませんでした"
fi
echo "::add-mask::${token}"

# 3. 後続ステップへ渡す。ログには出さない。
if [ -z "${GITHUB_ENV:-}" ]; then
  die "GITHUB_ENV が未設定です(CI の外で実行されています)"
fi
echo "VAULT_TOKEN=${token}" >> "$GITHUB_ENV"
echo "OpenBao へのログインに成功しました(role=${BAO_CI_ROLE}, backend=${BACKEND})"
