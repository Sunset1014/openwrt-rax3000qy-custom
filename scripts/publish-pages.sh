#!/usr/bin/env bash
# Publish signed apk kmod repository to gh-pages branch (/kmods/).
# Uses OpenWrt's own host apk + build private-key.pem matching /etc/apk/keys/ public key.
# Never publishes any private keys, credentials, or user-specific files.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
GH_TOKEN="${GH_TOKEN:-}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY env var required (owner/repo)}"
PAGES_URL="${PAGES_URL_OVERRIDE:-https://github.com/${GITHUB_REPOSITORY}.git}"

cd "$OPENWRT_DIR"
[ -s private-key.pem ] || { echo "private-key.pem missing!" >&2; exit 1; }
[ -s public-key.pem ] || { echo "public-key.pem missing!" >&2; exit 1; }

APK_BIN="$OPENWRT_DIR/staging_dir/host/bin/apk"
[ -x "$APK_BIN" ] || { echo "host apk tool missing at $APK_BIN" >&2; exit 1; }

if [ -z "${OPENSSL_BIN:-}" ]; then
    OPENSSL_BIN="openssl"
    if [ -x "$OPENWRT_DIR/staging_dir/host/bin/openssl" ]; then
        OPENSSL_BIN="$OPENWRT_DIR/staging_dir/host/bin/openssl"
    fi
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

pub_der_sha() {
    "$OPENSSL_BIN" ec -pubin -in "$1" -outform DER 2>/dev/null | sha256sum | awk '{print $1}'
}

# 1. Prove the signing keypair is self-consistent and matches the public key baked into rootfs /etc/apk/keys/.
"$OPENSSL_BIN" ec -in "$OPENWRT_DIR/private-key.pem" -pubout 2>/dev/null > "$STAGE/derived-pub.pem" || {
    echo "Failed to derive public key from private-key.pem" >&2; exit 1;
}
DERIVED_FP="$(pub_der_sha "$STAGE/derived-pub.pem")"
PUB_FP="$(pub_der_sha "$OPENWRT_DIR/public-key.pem")"
[ -n "$DERIVED_FP" ] && [ "$DERIVED_FP" != "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" ] || {
    echo "Failed to compute DER fingerprint of public key!" >&2; exit 1;
}
[ "$DERIVED_FP" = "$PUB_FP" ] || {
    echo "Derived public key does NOT match public-key.pem (DER fingerprint mismatch)!" >&2; exit 1;
}
ROOTFS_KEY_HIT=0
while IFS= read -r kf; do
    if [ "$(pub_der_sha "$kf")" = "$PUB_FP" ]; then
        ROOTFS_KEY_HIT=1
        echo "Matched rootfs apk key: $kf"
        break
    fi
done < <(find "$OPENWRT_DIR/build_dir" -path '*/etc/apk/keys/*.pem' -type f 2>/dev/null || true)
[ "$ROOTFS_KEY_HIT" = "1" ] || {
    echo "public-key.pem does NOT match any key in built rootfs /etc/apk/keys/! Refusing to publish." >&2
    exit 1
}

# 2. Resolve ARCH_PACKAGES (e.g. aarch64_cortex-a53).
ARCH_DIR="$(find bin/packages -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n1 || true)"
if [ -n "$ARCH_DIR" ]; then
    ARCH_PACKAGES="$(basename "$ARCH_DIR")"
else
    ARCH_PACKAGES="$(make -s -C "$OPENWRT_DIR" TOPDIR="$OPENWRT_DIR" -f - print-arch <<'EOF'
include rules.mk
print-arch:
	@echo $(ARCH_PACKAGES)
EOF
)"
fi
ARCH_PACKAGES="$(echo "$ARCH_PACKAGES" | tail -n1 | tr -d '[:space:]')"
echo "ARCH_PACKAGES=$ARCH_PACKAGES"
[ -n "$ARCH_PACKAGES" ] || { echo "Failed to resolve ARCH_PACKAGES" >&2; exit 1; }

# 3. Collect kmod-*.apk from OpenWrt package output dirs and merged staging dir (following symlinks).
mkdir -p "$STAGE/out/kmods"
declare -A SEEN_SHA=()
COUNT=0
while IFS= read -r f; do
    [ -f "$f" ] || continue
    bn="$(basename "$f")"
    h="$(sha256sum "$f" | awk '{print $1}')"
    if [ -n "${SEEN_SHA[$bn]:-}" ]; then
        if [ "${SEEN_SHA[$bn]}" != "$h" ]; then
            echo "Conflicting duplicate kmod basename $bn with different sha256!" >&2
            exit 1
        fi
        continue
    fi
    SEEN_SHA[$bn]="$h"
    cp -L "$f" "$STAGE/out/kmods/$bn"
    COUNT=$((COUNT + 1))
done < <( {
    [ ! -d staging_dir/packages ] || find -L staging_dir/packages -name 'kmod-*.apk' -print 2>/dev/null
    [ ! -d bin ] || find -L bin -name 'kmod-*.apk' -print 2>/dev/null
} | sort -u )

echo "Staged $COUNT distinct kmod .apk files."
[ "$COUNT" -ge 30 ] || { echo "Too few kmod packages found ($COUNT)" >&2; exit 1; }
ls "$STAGE/out/kmods/"kmod-ath11k-ahb-*.apk >/dev/null 2>&1 || { echo "kmod-ath11k-ahb apk missing from kmod set!" >&2; exit 1; }
ls "$STAGE/out/kmods/"kmod-cfg80211-*.apk >/dev/null 2>&1 || { echo "kmod-cfg80211 apk missing from kmod set!" >&2; exit 1; }

cp public-key.pem "$STAGE/out/kmods/public-key.pem"

# 4. Build signed packages.adb and companion indexes using OpenWrt's exact native commands.
(
    cd "$STAGE/out/kmods"
    "$APK_BIN" mkndx \
        --root "$OPENWRT_DIR" \
        --keys-dir "$OPENWRT_DIR" \
        --allow-untrusted \
        --sign "$OPENWRT_DIR/private-key.pem" \
        --output packages.adb \
        *.apk
    "$APK_BIN" adbdump --format json packages.adb | \
        python3 "$OPENWRT_DIR/scripts/make-index-json.py" -f apk -a "$ARCH_PACKAGES" - > index.json
    "$APK_BIN" adbdump --format json packages.adb | \
        python3 "$OPENWRT_DIR/scripts/make-index-json.py" -f apk -a "$ARCH_PACKAGES" -p - > Packages.manifest
    sha256sum *.apk packages.adb index.json Packages.manifest public-key.pem > SHA256SUMS
)

[ -s "$STAGE/out/kmods/packages.adb" ] || { echo "packages.adb empty!" >&2; exit 1; }
[ -s "$STAGE/out/kmods/index.json" ] || { echo "index.json empty!" >&2; exit 1; }
grep -q 'kmod-ath11k' "$STAGE/out/kmods/Packages.manifest" || { echo "Packages.manifest lacks kmod-ath11k!" >&2; exit 1; }

touch "$STAGE/out/.nojekyll"
cat > "$STAGE/out/index.html" <<EOF
<!doctype html>
<html lang="zh-CN">
<head><meta charset="utf-8"><title>CMCC RAX3000QY Custom OpenWrt — kmod repo</title></head>
<body>
<h2>CMCC RAX3000QY 专属 apk kmod 源</h2>
<p>仓库索引地址（已用固件内建公钥对应的私钥签名）：</p>
<pre>https://sunset1014.github.io/openwrt-rax3000qy-custom/kmods/packages.adb</pre>
<p>使用方法：刷机后由有线 SSH 本地写入 <code>/etc/apk/repositories.d/customfeeds.list</code>（或按发布说明操作），然后执行 <code>apk update</code>。</p>
<p><strong>警告：</strong>kmod 只能用于与本仓库构建完全匹配的固件（相同内核 vermagic，Release <code>build-r15-a1</code> 对应内核版本）。跨版本强装会导致内核模块无法加载。固件内已包含本方案所需的全部模块，本仓库仅作为补充备用。</p>
<p>固件下载与校验文件请查看仓库 Releases：<a href="https://github.com/${GITHUB_REPOSITORY}/releases">Releases</a>。</p>
</body>
</html>
EOF

if [ -z "$GH_TOKEN" ]; then
    echo "GH_TOKEN not set; skipping git push" >&2
    exit 1
fi

ASKPASS="$STAGE/askpass.sh"
cat > "$ASKPASS" <<EOF
#!/bin/sh
case "\$1" in
  *Username*) echo "x-access-token" ;;
  *) echo "$GH_TOKEN" ;;
esac
EOF
chmod 700 "$ASKPASS"
export GIT_ASKPASS="$ASKPASS"
export GIT_TERMINAL_PROMPT=0

PAGES_WORK="$STAGE/pages"
if git -c credential.helper= ls-remote --exit-code --heads "$PAGES_URL" gh-pages >/dev/null 2>&1; then
    git -c credential.helper= clone --depth 1 --branch gh-pages "$PAGES_URL" "$PAGES_WORK"
    rm -rf "$PAGES_WORK/kmods"
    mkdir -p "$PAGES_WORK/kmods"
    cp -a "$STAGE/out/kmods/." "$PAGES_WORK/kmods/"
    cp "$STAGE/out/index.html" "$PAGES_WORK/index.html"
    touch "$PAGES_WORK/.nojekyll"
else
    git -c credential.helper= init "$PAGES_WORK"
    git -C "$PAGES_WORK" checkout -b gh-pages
    cp -a "$STAGE/out/." "$PAGES_WORK/"
fi

cd "$PAGES_WORK"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git -c credential.helper= add -A
if git -c credential.helper= diff --cached --quiet; then
    echo "No changes to gh-pages."
else
    git -c credential.helper= commit -m "Publish signed apk kmod repo (run ${GITHUB_RUN_ID:-local})"
    git -c credential.helper= -c http.version=HTTP/1.1 push "$PAGES_URL" gh-pages
    echo "Pushed signed kmod repo to gh-pages branch."
fi
