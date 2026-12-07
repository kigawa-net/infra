#!/usr/bin/env bash
# bao CLI(OpenBao)を固定バージョンで導入する。
#
# 背景・方式は scripts/install-bws.sh と同一(#190):
#   - version を明示する(BAO_VERSION)。供給元が差し替えられた場合に検出できるようにする
#   - release に同梱された checksums.txt と照合してから install する
#   - CDN が壊れた tarball を 200 で返すことがあるため、checksum が一致するまで
#     数回ダウンロードし直す(--retry は「成功したが中身が壊れている」を再試行しない)
#
# version の更新はこのファイルの BAO_VERSION を書き換えるだけで済む。
# サーバー側(bao-02 / bao-03)と同じバージョンにする。
set -euo pipefail

# OpenBao のバージョン。release タグの v を除いた数字部(openbao_<ver>_linux_amd64.tar.gz)。
BAO_VERSION="${BAO_VERSION:-2.7.2}"

TARBALL="openbao_${BAO_VERSION}_linux_amd64.tar.gz"
SUMS="checksums.txt"
BASE="https://github.com/openbao/openbao/releases/download/v${BAO_VERSION}"

# release に同梱された checksum リストを使って、${TARBALL} の期待値を取る。
# (checksum ファイル自体も同じ release のアセットなので、同じ release から取得する)
for attempt in 1 2 3; do
  if curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o "SHA256SUMS" "${BASE}/${SUMS}"; then
    break
  fi
  if [ "$attempt" -eq 3 ]; then
    echo "ERROR: ${SUMS} を取得できません" >&2
    exit 1
  fi
  echo "WARNING: ${SUMS} の取得に失敗 (attempt ${attempt}/3)。再試行します" >&2
  sleep 3
done

expected=$(grep -E "[[:space:]]${TARBALL}\$" SHA256SUMS | awk '{print $1}')
if [ -z "$expected" ]; then
  echo "ERROR: ${SUMS} に ${TARBALL} の checksum がありません" >&2
  exit 1
fi

# checksum が一致するまで数回ダウンロードし直す(install-bws.sh と同じ理由)。
ok=0
for attempt in 1 2 3; do
  if curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o "${TARBALL}" "${BASE}/${TARBALL}" \
    && echo "${expected}  ${TARBALL}" | sha256sum -c -; then
    ok=1
    break
  fi
  echo "WARNING: ${TARBALL} の取得または checksum が失敗 (attempt ${attempt}/3)。再試行します" >&2
  rm -f "${TARBALL}"
  if [ "$attempt" -lt 3 ]; then
    sleep 3
  fi
done
if [ "$ok" -ne 1 ]; then
  echo "ERROR: ${TARBALL} の checksum が一致しません" >&2
  exit 1
fi

# tarball は bao / LICENSE / README.md / CHANGELOG.md を含む。バイナリだけ取り出す。
tar -xzf "${TARBALL}" bao
rm -f "${TARBALL}" SHA256SUMS
chmod 0755 bao
sudo mv bao /usr/local/bin/
bao --version
