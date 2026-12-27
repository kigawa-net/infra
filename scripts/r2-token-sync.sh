#!/usr/bin/env bash
# Terraform が発行した R2 の S3 資格情報を、利用側に反映する。
#
#   ./scripts/r2-token-sync.sh terraform_state
#   ./scripts/r2-token-sync.sh terraform_state --bws      # BWS の backend 用 secret も更新
#   ./scripts/r2-token-sync.sh etcd_backup --profile etcd-backup --bws
#
# 何をするか:
#   1. hardware/cloudflare の output `r2_tokens` から指定キーの Access Key ID / Secret Access Key を取る
#   2. ~/.aws/credentials の [<profile>] を書き換える (既定 r2。既存ファイルは .bak に退避)
#   3. --bws を付けたときだけ、下の case に列挙した対応する BWS secret も更新する
#   4. terraform_state のときは、新しい資格情報で state が読めることを確認する
#      失敗したら ~/.aws/credentials を元に戻して異常終了する
#      (etcd_backup は S3 に書けることを手で確認する。bucket のオブジェクト PUT/GET/DELETE が通れば可)
#
# 前提:
#   - hardware/cloudflare の state を読める資格情報があること
#     (例: AWS_PROFILE=r2、または AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY)
#   - --bws を使うときは BWS_ACCESS_TOKEN があること (~/.bws_token を読む。既定では読まない)
#
# 値は標準出力に出さない。
set -euo pipefail

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
module_dir="$repo_dir/hardware/cloudflare"

key="${1:?usage: $0 <token-key> [--profile NAME] [--bws]}"
shift || true

profile="r2"
use_bws=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) profile="${2:?--profile requires a value}"; shift 2 ;;
    --bws) use_bws=1; shift ;;
    -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# 各キーに対応する BWS secret の ID。
#   terraform_state: hardware/run.sh / platform/run.sh が backend 用に読む
#   etcd_backup:     hardware/k8s2 の etcd_backup_r2_* (variables.tf の既定値)
case "$key" in
  terraform_state)
    bws_access_key_id_secret="eb5eb0e8-2a4a-4398-a756-b37000d87d64"
    bws_secret_key_secret="c39086cc-e112-40eb-b19f-b37000d89090"
    ;;
  etcd_backup)
    bws_access_key_id_secret="dcb5a742-001d-4b04-9581-b4dd00263c30"
    bws_secret_key_secret="c4779430-503a-4cc0-b4fd-b4dd00263d66"
    ;;
  fortis_backup)
    # kigawa-net-k8s fortis/fortis-backup-cronjob がクラスタ外コピーに使う
    bws_access_key_id_secret="ffdeae24-6740-4d11-8efb-b525006a58d5"
    bws_secret_key_secret="13dbdd47-4849-4138-9b8d-b525006a597f"
    ;;
  *)
    bws_access_key_id_secret=""
    bws_secret_key_secret=""
    ;;
esac

creds=$(terraform -chdir="$module_dir" output -json r2_tokens)
access_key_id=$(jq -r --arg k "$key" '.[$k].access_key_id // empty' <<<"$creds")
secret_access_key=$(jq -r --arg k "$key" '.[$k].secret_access_key // empty' <<<"$creds")
if [ -z "$access_key_id" ] || [ -z "$secret_access_key" ]; then
  echo "r2-token-sync: output r2_tokens[$key] が見つからない。terraform apply 済みか確認する" >&2
  exit 1
fi

creds_file="$HOME/.aws/credentials"
backup_file="$creds_file.bak"
if [ -e "$creds_file" ]; then
  cp -p "$creds_file" "$backup_file"
fi

# 秘密は環境変数ではなく 0600 の一時ファイル経由で渡し、argv に出さない。
tmp_json=$(mktemp)
chmod 600 "$tmp_json"
trap 'rm -f "$tmp_json"' EXIT
jq -n --arg p "$profile" --arg a "$access_key_id" --arg s "$secret_access_key" \
  '{profile:$p,ak:$a,sk:$s}' >"$tmp_json"

python3 - "$creds_file" "$tmp_json" <<'PY'
import json, os, re, sys, tempfile

path = sys.argv[1]
with open(sys.argv[2], encoding="utf-8") as f:
    data = json.load(f)
profile, ak, sk = data["profile"], data["ak"], data["sk"]
block = f"[{profile}]\naws_access_key_id = {ak}\naws_secret_access_key = {sk}\n"

os.makedirs(os.path.dirname(path), exist_ok=True)
text = ""
if os.path.exists(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()

pattern = re.compile(rf"^\[{re.escape(profile)}\]\s*$.*?(?=^\[|\Z)", re.M | re.S)
if pattern.search(text):
    new = pattern.sub(block + "\n", text, count=1)
else:
    new = (text.rstrip("\n") + "\n\n" + block) if text.strip() else block

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
os.fchmod(fd, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(new)
os.replace(tmp, path)
print(f"wrote [{profile}] to {path}")
PY

restore() {
  if [ -e "$backup_file" ]; then
    cp -p "$backup_file" "$creds_file"
  else
    rm -f "$creds_file"
  fi
}

if [ "$key" = "terraform_state" ]; then
  echo "verifying: terraform state list (profile $profile)"
  if ! env -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY AWS_PROFILE="$profile" \
       terraform -chdir="$module_dir" state list >/dev/null; then
    echo "r2-token-sync: 新しい資格情報で state を読めない。~/.aws/credentials を戻した" >&2
    restore
    exit 1
  fi
  echo "ok: 新しい資格情報で state を読める"
fi

if [ "$use_bws" -eq 1 ]; then
  if [ -z "$bws_access_key_id_secret" ]; then
    echo "r2-token-sync: $key に対応する BWS secret の ID が未定義 (--bws は terraform_state / etcd_backup に対応)" >&2
    exit 1
  fi
  if [ -z "${BWS_ACCESS_TOKEN:-}" ]; then
    echo "r2-token-sync: --bws には BWS_ACCESS_TOKEN が必要 (例: export BWS_ACCESS_TOKEN=\$(cat ~/.bws_token))" >&2
    exit 1
  fi
  if ! command -v bws >/dev/null 2>&1; then
    echo "r2-token-sync: bws が PATH に無い (例: export PATH=\"\$HOME/.local/bin:\$PATH\")" >&2
    exit 1
  fi
  bws secret edit "$bws_access_key_id_secret" --value "$access_key_id" --output none
  bws secret edit "$bws_secret_key_secret" --value "$secret_access_key" --output none
  echo "ok: BWS の $key 用 secret を更新した"
fi
