#!/usr/bin/env python3
"""Forgejo の SSH 証明書を offline refresh token で無言更新する。

- `~/.step/forgejo-offline-token`      : Keycloak の offline refresh token (0600)
- `~/.step/forgejo-oidc-client-secret` : Keycloak client `step-ca` の secret (0600)
- `~/.ssh/forgejo_step{,-cert.pub}`    : 更新する鍵と証明書

終了コード: 0=成功, 2=refresh token が無効(Device Flow にフォールバック), 1=その他
"""
import json
import os
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REALM = "develop"
TOKEN_URL = f"https://user.kigawa.net/realms/{REALM}/protocol/openid-connect/token"
CLIENT_ID = "step-ca"
PRINCIPAL = os.environ.get("FORGEJO_SSH_PRINCIPAL", "account@kigawa.net")
STEP = os.environ.get("STEP_BIN", os.path.expanduser("~/.local/bin/step"))
HOME = Path.home()
REFRESH_PATH = HOME / ".step" / "forgejo-offline-token"
SECRET_PATH = HOME / ".step" / "forgejo-oidc-client-secret"
EMPTY_PATH = HOME / ".step" / "forgejo-empty"
KEY_PATH = HOME / ".ssh" / "forgejo_step"


def token_request(refresh, secret):
    body = urllib.parse.urlencode({
        "grant_type": "refresh_token",
        "refresh_token": refresh,
        "client_id": CLIENT_ID,
        "client_secret": secret,
    }).encode()
    req = urllib.request.Request(
        TOKEN_URL, data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode())


def main():
    if not REFRESH_PATH.exists() or not SECRET_PATH.exists():
        print("offline token / client secret がありません", file=sys.stderr)
        return 2
    refresh = REFRESH_PATH.read_text().strip()
    secret = SECRET_PATH.read_text().strip()

    status, token = token_request(refresh, secret)
    if status != 200:
        error = token.get("error", "")
        print(f"refresh failed: {status} {error}", file=sys.stderr)
        return 2 if error in ("invalid_grant", "invalid_token") else 1

    id_token = token.get("id_token")
    if not id_token:
        print("refresh response に id_token がありません", file=sys.stderr)
        return 1
    new_refresh = token.get("refresh_token")
    if new_refresh and new_refresh != refresh:
        tmp = REFRESH_PATH.with_suffix(".tmp")
        tmp.write_text(new_refresh)
        os.chmod(tmp, 0o600)
        os.replace(tmp, REFRESH_PATH)

    KEY_PATH.parent.mkdir(mode=0o700, exist_ok=True)

    cmd = [
        STEP, "ssh", "certificate",
        "--token", id_token,
        "--no-agent",
        "--kty", "OKP", "--curve", "Ed25519",
        "--no-password", "--insecure", "--force",
        PRINCIPAL, str(KEY_PATH),
    ]
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(result.stdout[-1000:], file=sys.stderr)
        print(result.stderr[-1000:], file=sys.stderr)
        return 1
    print(f"renewed {KEY_PATH}-cert.pub", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
