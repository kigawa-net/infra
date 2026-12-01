#!/usr/bin/env python3
"""Forgejo の git over SSH 用ラッパー(ゼロタップ更新)。

git が ssh を呼ぶたびに `~/.ssh/forgejo_step-cert.pub` の残り時間を見る。
- 有効なら、そのまま ssh を exec する。
- 無い/10分以内に切れるなら `~/.local/bin/forgejo-renew` で offline refresh token を使って
  無言更新し、そのまま ssh を exec する。
- refresh token が無効なら Device Flow (`step ssh certificate --console`) にフォールバックする。

使い方: `git config --global core.sshCommand ~/.local/bin/forgejo-ssh`
"""
import datetime
import os
import re
import subprocess
import sys
import time

FORGEJO_HOST = os.environ.get("FORGEJO_SSH_HOST", "git-ssh.kigawa.net")
PRINCIPAL = os.environ.get("FORGEJO_SSH_PRINCIPAL", "account@kigawa.net")
PROVISIONER = os.environ.get("FORGEJO_SSH_PROVISIONER", "keycloak")
STEP = os.environ.get("STEP_BIN", os.path.expanduser("~/.local/bin/step"))
RENEW = os.environ.get("FORGEJO_SSH_RENEW", os.path.expanduser("~/.local/bin/forgejo-renew"))
KEY_PATH = os.path.expanduser(os.environ.get("FORGEJO_SSH_KEY", "~/.ssh/forgejo_step"))
CERT_PATH = KEY_PATH + "-cert.pub"
EMPTY_PATH = os.path.expanduser("~/.step/forgejo-empty")
MIN_VALID_SECONDS = int(os.environ.get("FORGEJO_SSH_MIN_VALID", "600"))
FORCE_RENEW = os.environ.get("FORGEJO_SSH_FORCE_RENEW") == "1"


def run(args):
    return subprocess.run(args, capture_output=True, text=True)


def target_is_forgejo(args):
    return any(FORGEJO_HOST in a for a in args)


def cert_valid_until(path):
    if not os.path.exists(path):
        return 0
    result = run(["ssh-keygen", "-Lf", path])
    if result.returncode != 0 or PRINCIPAL not in result.stdout:
        return 0
    match = re.search(r"Valid: from .*? to (.+)", result.stdout)
    if not match:
        return 0
    value = match.group(1).strip()
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%b %d %H:%M:%S %Y", "%Y-%m-%d %H:%M:%S"):
        try:
            return int(datetime.datetime.strptime(value, fmt).timestamp())
        except ValueError:
            continue
    return 0


def has_valid_cert():
    if FORCE_RENEW:
        return False
    return cert_valid_until(CERT_PATH) > int(time.time()) + MIN_VALID_SECONDS


def exec_ssh(args):
    os.execvp("ssh", ["ssh"] + args)


def main():
    args = sys.argv[1:]
    if not target_is_forgejo(args):
        exec_ssh(args)

    if has_valid_cert():
        exec_ssh(args)

    print("Forgejo の SSH 証明書を更新します...", file=sys.stderr)
    if os.path.exists(RENEW) and subprocess.call([RENEW], stdout=sys.stderr) == 0:
        exec_ssh(args)

    print(
        "offline token が使えないため Device Flow にフォールバックします。\n"
        "表示された URL をスマホなどのブラウザで開いて承認してください。",
        file=sys.stderr,
    )
    rc = subprocess.call([
        STEP, "ssh", "certificate", "--console", "--no-agent",
        "--kty", "OKP", "--curve", "Ed25519",
        "--no-password", "--insecure", "--force",
        "--provisioner", PROVISIONER, PRINCIPAL, KEY_PATH,
    ], stdout=sys.stderr)
    if rc != 0:
        print("Device Flow が完了しなかったため、git の SSH 接続を中止します。", file=sys.stderr)
        sys.exit(rc)

    exec_ssh(args)


if __name__ == "__main__":
    main()
