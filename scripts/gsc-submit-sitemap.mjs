#!/usr/bin/env node
// Search Console の sitemap をサービスアカウントで送信する。
//
//   node scripts/gsc-submit-sitemap.mjs \
//     --key /path/to/sa.json \
//     --site sc-domain:kigawa.net \
//     --sitemap https://dopaikusa.kigawa.net/sitemap.xml
//
// サービスアカウントは Search Console のプロパティにオーナー（または Full）で
// 追加されている必要がある。依存パッケージは無し（Node の crypto と fetch だけ）。

import { readFileSync } from "node:fs";
import { createSign } from "node:crypto";

const args = new Map();
for (let i = 2; i < process.argv.length; i += 2) {
  args.set(process.argv[i].replace(/^--/, ""), process.argv[i + 1]);
}

const keyPath = args.get("key");
const site = args.get("site") ?? "sc-domain:kigawa.net";
const sitemap = args.get("sitemap");

if (!keyPath || !sitemap) {
  console.error("usage: --key <sa.json> [--site sc-domain:kigawa.net] --sitemap <url>");
  process.exit(2);
}

const key = JSON.parse(readFileSync(keyPath, "utf8"));
const b64 = (value) => Buffer.from(value).toString("base64url");
const now = Math.floor(Date.now() / 1000);
const unsigned = [
  b64(JSON.stringify({ alg: "RS256", typ: "JWT" })),
  b64(
    JSON.stringify({
      iss: key.client_email,
      scope: "https://www.googleapis.com/auth/webmasters",
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    }),
  ),
].join(".");
const signer = createSign("RSA-SHA256");
signer.update(unsigned);
const jwt = `${unsigned}.${signer.sign(key.private_key, "base64url")}`;

const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
  method: "POST",
  headers: { "content-type": "application/x-www-form-urlencoded" },
  body: new URLSearchParams({
    grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
    assertion: jwt,
  }),
});
const tokenJson = await tokenRes.json();
if (!tokenRes.ok) {
  console.error("token error", tokenRes.status, tokenJson.error, tokenJson.error_description);
  process.exit(1);
}

const url = `https://www.googleapis.com/webmasters/v3/sites/${encodeURIComponent(site)}/sitemaps/${encodeURIComponent(sitemap)}`;
const res = await fetch(url, {
  method: "PUT",
  headers: { authorization: `Bearer ${tokenJson.access_token}` },
});
if (!res.ok) {
  console.error("submit error", res.status, await res.text());
  process.exit(1);
}
console.log(`submitted ${sitemap} to ${site} (${res.status})`);
