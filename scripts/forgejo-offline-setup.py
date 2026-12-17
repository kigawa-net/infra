#!/usr/bin/env python3
"""Keycloak の Device Flow で offline refresh token を取得する(初回のみ)。"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REALM = "develop"
BASE = f"https://user.kigawa.net/realms/{REALM}"
CLIENT_ID = "step-ca"
SCOPE = "openid email offline_access"
TOKEN_PATH = Path.home() / ".step" / "forgejo-offline-token"
SECRET_PATH = Path.home() / ".step" / "forgejo-oidc-client-secret"
ID_TOKEN_PATH = Path("/tmp/opencode/forgejo-id-token")


def client_secret():
    # pod など kubectl(prod) が使えない環境では、事前に置いた secret を使う。
    # 取得方法: `step ca provisioner list`（ca.kigawa.net を信頼するだけで可）。
    if SECRET_PATH.exists():
        return SECRET_PATH.read_text().strip()
    raw = subprocess.run(
        ["kubectl", "--context", "prod", "-n", "platform-stepca", "get", "secret",
         "step-ca-secrets", "-o", "json"],
        capture_output=True, text=True, check=True,
    ).stdout
    data = json.loads(raw)["data"]
    return base64.b64decode(data["oidc-client-secret"]).decode().strip()


def post(path, data):
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(BASE + path, data=body,
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode())


def main():
    secret = client_secret()
    TOKEN_PATH.parent.mkdir(parents=True, exist_ok=True)
    SECRET_PATH.write_text(secret)
    os.chmod(SECRET_PATH, 0o600)
    status, device = post("/protocol/openid-connect/auth/device", {
        "client_id": CLIENT_ID,
        "client_secret": secret,
        "scope": SCOPE,
    })
    if status != 200:
        print("device endpoint failed", status, device, file=sys.stderr)
        return 1
    url = device.get("verification_uri_complete") or (
        device["verification_uri"] + "?user_code=" + device["user_code"]
    )
    print("OPEN_URL=" + url, flush=True)
    print("CODE=" + device.get("user_code", ""), flush=True)

    interval = int(device.get("interval", 5))
    deadline = time.time() + int(device.get("expires_in", 600))
    while time.time() < deadline:
        time.sleep(interval)
        status, token = post("/protocol/openid-connect/token", {
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": device["device_code"],
            "client_id": CLIENT_ID,
            "client_secret": secret,
        })
        if status == 200:
            refresh = token.get("refresh_token")
            id_token = token.get("id_token")
            if not refresh or not id_token:
                print("missing refresh/id token", file=sys.stderr)
                return 1
            TOKEN_PATH.parent.mkdir(parents=True, exist_ok=True)
            TOKEN_PATH.write_text(refresh)
            os.chmod(TOKEN_PATH, 0o600)
            ID_TOKEN_PATH.write_text(id_token)
            os.chmod(ID_TOKEN_PATH, 0o600)
            print("OK refresh_len=%d id_len=%d" % (len(refresh), len(id_token)), flush=True)
            return 0
        error = token.get("error")
        if error == "authorization_pending":
            continue
        if error == "slow_down":
            interval += 5
            continue
        print("token error", status, token, file=sys.stderr)
        return 1
    print("device flow timed out", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
