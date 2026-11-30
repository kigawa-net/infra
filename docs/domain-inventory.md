# Cloudflare ドメイン棚卸し

生成: `scripts/inventory-dns.sh` (UTC 2026-11-30T06:29:49Z)

> レコード内容を含む。トークン・更新用パスワードは含まない。
> 使用したトークンが見えるゾーンのみを対象とする（見えないゾーンの有無は別途確認する）。
> ACME(DNS-01)の `_acme-challenge.*` は既定で除外（`--include-acme` で含める）。

## ゾーン一覧

| zone | zone_id | status | paused | account |
| --- | --- | --- | --- | --- |
| kigawa.net | `ac52b110a9b655a56a9738d95bc28591` | active | false | kigawa |

## kigawa.net

| name | type | content | proxied | ttl | priority | comment |
| --- | --- | --- | --- | --- | --- | --- |
| bao-02.kigawa.net | A | 207.231.111.196 | false | 1 |  |  |
| bao-03.kigawa.net | A | 143.203.220.195 | false | 1 |  |  |
| base.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| codingcraft-dev.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| diver.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| ftb.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| harbor.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| k8s.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| latte-dev.kigawa.net | A | 74.208.55.86 | false | 1 |  |  |
| web-base.kigawa.net | A | 74.208.55.86 | true | 1 |  |  |
| codingcraft-test.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| dopaikusa.kigawa.net | CNAME | web-base.kigawa.net | true | 1 |  |  |
| el4s.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| el4s-realtime.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| el-6.kigawa.net | CNAME | web-base.kigawa.net | true | 1 |  |  |
| *.kigawa.net | CNAME | web-base.kigawa.net | true | 1 |  |  |
| kigawa.net | CNAME | web-base.kigawa.net | true | 1 |  |  |
| kizuna.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| mc.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| nextcloud.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| ssh.kigawa.net | CNAME | base.kigawa.net | false | 1 |  |  |
| kigawa.net | MX | kigawa.sakura.ne.jp | false | 1 | 0 |  |
| _atproto.kigawa.net | TXT | "did=did:plc:akaxu3viygesttyih7nevcgk" | false | 1 |  |  |
| _discord.kigawa.net | TXT | "dh=506b0be919d51deb7c082fbebe39aa62dad603fb" | false | 1 |  |  |
| _dmarc.kigawa.net | TXT | v=DMARC1; p=quarantine; aspf=r; adkim=r | false | 1 |  |  |
| kigawa.net | TXT | "MS=ms86859199" | false | 1 |  |  |
| kigawa.net | TXT | "v=spf1 a:www2160.sakura.ne.jp mx include:freee.co.jp ~all" | false | 1 |  |  |
| kigawa.net | TXT | google-site-verification=3lzpJLM259kL4oLJDOQOwBTX8p1oPaOzrTix8eM5JZM | false | 3600 |  |  |
| rs20240819._domainkey.kigawa.net | TXT | v=DKIM1; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAu99alb+1txhBtW+cQ3Cq12bPZMD1mZ5IDYgV/sh73cb+QV6l/WvXGuea0ew1woNvobLKByA6SCSliI4sibQ1V8Yh/A3zC/IOxccUu0hmd36BalMXbarKX9UZRMARcd1mrsmQ+4VLXyHj7RkDHgaiprHduobs6/qUZWgFkRjH1CCDbgc08Cd6sxc2APwlynJO/zNCdnQx+kNaMTz9I3Xtf2tU9xbZWJur2UcQfbSKs0Z3ZY+5pkRFpspMDCAWDQb/nZNaMd0ADaZVkMmqu0BxX7EBbjoUZ39I3uYZBIVuTw6+iuVzZ+sLhkpQOefcQ0CyZ3n4PThCx2YWE2OyZaQ4gQIDAQAB | false | 1 |  |  |
| mivra-admin.kigawa.net | AAAA | 100:: | true | 1 |  |  |
| mivra-admin-staging.kigawa.net | AAAA | 100:: | true | 1 |  |  |
| mivra.kigawa.net | AAAA | 100:: | true | 1 |  |  |
| mivra-staging.kigawa.net | AAAA | 100:: | true | 1 |  |  |

合計: 33 レコード（ACME challenge 29 件を除外）

