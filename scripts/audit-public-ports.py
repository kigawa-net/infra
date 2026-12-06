#!/usr/bin/env python3
"""公開 IP で、想定外の TCP ポートが開いていないかを確認する。

- 定期的に実行し、ufw / listener の設定が戻って管理サービスが露出したら fail する。
- 秘密は使わない。対象は自分の管理下の固定 IP のみ。
- 「開いているべきポート」が閉じている場合は警告だけにする(一時的な
  egress 制限やタイムアウトで誤検知しないため)。想定外に開いた場合だけ fail。
"""

from __future__ import annotations

import socket
import sys
from concurrent.futures import ThreadPoolExecutor

# host -> (IP, 開いていてよい TCP ポート)
# 8200 は 2026-12-06(Forgejo PR #20)から公開インターフェース用の listener を
# Terraform 管理下に置き、外部から UI に到達できる状態が正(#469)。
# 8201(Raft)は公開しない。
HOSTS = {
    "ionos": ("74.208.55.86", {22, 80, 443}),
    "bao-02": ("207.231.111.196", {22, 11010, 8200}),
    "bao-03": ("143.203.220.195", {22, 11010, 8200}),
}

# 管理系・データベース・メトリクスなど、公開されていないことを確認したいポート
PORTS = sorted(
    {
        22, 80, 443, 3000, 3001, 5432, 5601, 6443, 8080, 8200, 8201, 8404,
        8443, 9000, 9090, 9100, 2379, 2380, 5240, 5270, 11010, 15888,
    }
)

TIMEOUT_SECONDS = 3
MAX_WORKERS = 24


def is_open(host: str, port: int) -> bool:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(TIMEOUT_SECONDS)
    try:
        sock.connect((host, port))
        return True
    except OSError:
        return False
    finally:
        sock.close()


def scan(ip: str) -> set[int]:
    with ThreadPoolExecutor(max_workers=MAX_WORKERS) as pool:
        results = pool.map(lambda p: (p, is_open(ip, p)), PORTS)
        return {port for port, opened in results if opened}


def main() -> int:
    unexpected_total: dict[str, set[int]] = {}
    for name, (ip, expected) in HOSTS.items():
        open_ports = scan(ip)
        unexpected = open_ports - expected
        missing = expected - open_ports
        print(f"{name} ({ip}): open={sorted(open_ports)}")
        if missing:
            print(f"  warning: 開いているべきポートが閉じています: {sorted(missing)}")
        if unexpected:
            print(f"  unexpected: {sorted(unexpected)}", file=sys.stderr)
            unexpected_total[name] = unexpected

    if unexpected_total:
        print("\n想定外の公開ポートがあります:", file=sys.stderr)
        for name, ports in unexpected_total.items():
            print(f"  {name}: {sorted(ports)}", file=sys.stderr)
        return 1
    print("\nOK: 想定外の公開ポートはありません")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
