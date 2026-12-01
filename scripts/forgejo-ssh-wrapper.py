#!/usr/bin/env python3
"""Forgejo の git over SSH 用ラッパー。

git が ssh を呼ぶたびに、agent 内の OIDC 証明書(principal)の残り時間を見る。
- 有効なら、そのまま ssh を exec する(通常の git 操作は何も変わらない)。
- 無い/10分以内に切れるなら、Device Flow (`step ssh login --console`) を自動で開始する。
  表示された URL をスマホで承認すると証明書が agent に入り、そのまま ssh が続行する。

使い方: `git config --global core.sshCommand ~/.local/bin/forgejo-ssh`
"""
import datetime
import os
import re
import subprocess
import sys
import tempfile
import time

FORGEJO_HOST = os.environ.get("FORGEJO_SSH_HOST", "git-ssh.kigawa.net")
PRINCIPAL = os.environ.get("FORGEJO_SSH_PRINCIPAL", "account@kigawa.net")
PROVISIONER = os.environ.get("FORGEJO_SSH_PROVISIONER", "keycloak")
STEP = os.environ.get("STEP_BIN", os.path.expanduser("~/.local/bin/step"))
MIN_VALID_SECONDS = int(os.environ.get("FORGEJO_SSH_MIN_VALID", "600"))
FORCE_RENEW = os.environ.get("FORGEJO_SSH_FORCE_RENEW") == "1"


def run(args, **kwargs):
    return subprocess.run(args, capture_output=True, text=True, **kwargs)


def target_is_forgejo(args):
    return any(FORGEJO_HOST in a for a in args)


def agent_cert_lines():
    result = run(["ssh-add", "-L"])
    if result.returncode != 0:
        return []
    return [line for line in result.stdout.splitlines() if "-cert-v01@openssh.com" in line]


def cert_valid_until(line):
    """証明書の Valid: ... to <time> を epoch 秒で返す。principal が違えば 0。"""
    with tempfile.NamedTemporaryFile("w", suffix=".pub", delete=False) as f:
        f.write(line + "\n")
        path = f.name
    try:
        result = run(["ssh-keygen", "-Lf", path])
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass
    if PRINCIPAL not in result.stdout:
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
    now = int(time.time())
    return any(cert_valid_until(line) > now + MIN_VALID_SECONDS for line in agent_cert_lines())


def main():
    args = sys.argv[1:]
    if not target_is_forgejo(args):
        os.execvp("ssh", ["ssh"] + args)

    if has_valid_cert():
        os.execvp("ssh", ["ssh"] + args)

    print(
        "Forgejo の SSH 証明書が無い/期限切れです。Device Flow を開始します。\n"
        "表示された URL をスマホなどのブラウザで開いて承認してください。",
        file=sys.stderr,
    )
    rc = subprocess.call(
        [STEP, "ssh", "login", "--console", "--provisioner", PROVISIONER, PRINCIPAL]
    )
    if rc != 0:
        print("Device Flow が完了しなかったため、git の SSH 接続を中止します。", file=sys.stderr)
        sys.exit(rc)

    os.execvp("ssh", ["ssh"] + args)


if __name__ == "__main__":
    main()
