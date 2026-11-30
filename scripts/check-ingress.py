#!/usr/bin/env python3
"""records.yaml の ingress 宣言と、クラスタの Ingress ホストを突き合わせる。

- records.yaml の各 public レコードに `ingress: true|false` を書く。
  true  → 同じホストの Ingress がクラスタに存在すること
  false → 存在しないこと
- wildcard (`*`) は対象外。
- ゾーン内の Ingress ホストが、明示レコードにも wildcard にも無い場合はエラー。

使い方:
  python3 scripts/check-ingress.py                       # kubectl --context prod
  python3 scripts/check-ingress.py --context dev
  kubectl --context prod get ingress -A -o json > /tmp/ing.json
  python3 scripts/check-ingress.py --ingress-json /tmp/ing.json

依存: PyYAML
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
RECORDS = ROOT / "hardware" / "dns" / "records.yaml"


def fqdn(zone, name):
    name = str(name)
    if name in ("@", "", zone, zone + "."):
        return zone
    if name.endswith("."):
        return name.rstrip(".")
    return f"{name}.{zone}"


def load_ingress_hosts(args):
    if args.ingress_json:
        raw = sys.stdin.read() if args.ingress_json == "-" else Path(args.ingress_json).read_text()
        data = json.loads(raw)
    else:
        cmd = ["kubectl", "--context", args.context, "get", "ingress", "-A", "-o", "json"]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0:
            print(f"kubectl failed: {(r.stderr or '').strip()}", file=sys.stderr)
            raise SystemExit(2)
        data = json.loads(r.stdout)

    hosts = set()
    for item in data.get("items", []):
        for rule in item.get("spec", {}).get("rules", []) or []:
            host = rule.get("host")
            if host:
                hosts.add(host.rstrip(".").lower())
        for tls in item.get("spec", {}).get("tls", []) or []:
            for host in tls.get("hosts", []) or []:
                hosts.add(host.rstrip(".").lower())
    return hosts


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--context", default="prod", help="kubectl context (default: prod)")
    parser.add_argument("--ingress-json", help="kubectl get ingress -A -o json の出力ファイル ('-' で stdin)")
    args = parser.parse_args()

    data = yaml.safe_load(RECORDS.read_text())
    zones = data.get("zones", {})
    records = data.get("records", [])
    ingress_hosts = load_ingress_hosts(args)

    errors = []
    warnings = []
    checked = 0

    for zone in zones:
        public_zone = any(r.get("zone") == zone and "public" in r for r in records)
        declared_hosts = set()
        for r in records:
            if r.get("zone") != zone or "public" not in r or "ingress" not in r:
                continue
            if str(r["name"]) != "*":
                declared_hosts.add(fqdn(zone, r["name"]).lower())

        explicit = set()
        has_wildcard = False
        for r in records:
            if r.get("zone") != zone or "public" not in r:
                continue
            name = str(r["name"])
            if name == "*":
                has_wildcard = True
                continue
            host = fqdn(zone, name)
            explicit.add(host.lower())
            if "ingress" not in r:
                if host.lower() not in declared_hosts:
                    warnings.append(f"{host}: ingress 宣言が無い")
                continue
            checked += 1
            exists = host.lower() in ingress_hosts
            if r["ingress"] and not exists:
                errors.append(f"{host}: ingress: true だが Ingress が無い")
            if not r["ingress"] and exists:
                errors.append(f"{host}: ingress: false だが Ingress がある")

        if not public_zone:
            continue

        for host in sorted(ingress_hosts):
            if host == zone or not host.endswith("." + zone):
                continue
            if host not in explicit and not has_wildcard:
                errors.append(f"{host}: Ingress はあるが、records.yaml にも wildcard にも無い")

    print(f"checked: {checked} records, ingress hosts: {len(ingress_hosts)}")
    for w in warnings:
        print(f"WARN: {w}")
    for e in errors:
        print(f"ERROR: {e}")
    if errors:
        return 1
    print("OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
