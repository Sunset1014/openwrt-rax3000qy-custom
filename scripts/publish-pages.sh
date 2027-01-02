#!/usr/bin/env bash
# Publish signed apk kmod repository to gh-pages branch (/kmods/).
# Uses OpenWrt's own host apk + build private-key.pem matching /etc/apk/keys/ public key.
# Never publishes any private keys, credentials, or user-specific files.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
GH_TOKEN="${GH_TOKEN:-}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY env var required (owner/repo)}"
GITHUB_ACTOR="${GITHUB_ACTOR:-github-actions[bot]}"

cd "$OPENWRT_DIR"
[ -s private-key.pem ] || { echo "private-key.pem missing!" >&2; exit 1; }
[ -s public-key.pem ] || { echo "public-key.pem missing!" >&2; exit 1; }

APK_BIN="$OPENWRT_DIR/staging_dir/host/bin/apk"
[ -x "$APK_BIN" ] || { echo "host apk tool missing at $APK_BIN" >&2; exit 1; }

ARCH_DIR="$(find bin/packages -mindepth 1 -maxdepth 1 -type d | head -n1)"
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

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/out/kmods"

COUNT=0
while IFS= read -r f; do
    cp "$f" "$STAGE/out/kmods/"
    COUNT=$((COUNT + 1))
done < <(find bin/packages -type f -name 'kmod-*.apk' | sort)

[ "$COUNT" -gt 10 ] || { echo "Too few kmod packages found ($COUNT)" >&2; exit 1; }
echo "Staged $COUNT kmod .apk files."

cp public-key.pem "$STAGE/out/kmods/public-key.pem"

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
    sha256sum *.apk packages.adb index.json Packages.manifest > SHA256SUMS
)

[ -s "$STAGE/out/kmods/packages.adb" ] || { echo "packages.adb empty!" >&2; exit 1; }
[ -s "$STAGE/out/kmods/index.json" ] || { echo "index.json empty!" >&2; exit 1; }

cat > "$STAGE/out/index.html" <<EOF
<!doctype html>
<html lang="zh-CN">
<head><meta charset="utf-8"><title>CMCC RAX3000QY Custom OpenWrt — kmod repo</title></head>
<body>
<h2>CMCC RAX3000QY 专属 apk kmod 源</h2>
<p>仓库路径：<code>./kmods/</code>（apk v3 格式，含 <code>packages.adb</code> / <code>index.json</code>，已用固件内建公钥对应的私钥签名）。</p>
<p><strong>警告：</strong>kmod 只能用于与本仓库构建完全匹配的固件（相同内核 vermagic）。跨版本强装会导致内核模块无法加载甚至死机。固件内已包含本方案所需的全部模块，本仓库仅作为补充备用。</p>
<p>固件版本信息请查看仓库 Releases。</p>
</body>
</html>
EOF

# Push to gh-pages branch without exposing token on command line
if [ -z "$GH_TOKEN" ]; then
    echo "GH_TOKEN not set; skipping git push" >&2
    exit 1
fi

ASKPASS="$(mktemp)"
chmod 700 "$ASKPASS"
cat > "$ASKPASS" <<EOF
#!/bin/sh
case "\$1" in
  *Username*) echo "$GITHUB_ACTOR" ;;
  *) echo "$GH_TOKEN" ;;
esac
EOF
export GIT_ASKPASS="$ASKPASS"
export GIT_TERMINAL_PROMPT=0

PAGES_URL="https://github.com/${GITHUB_REPOSITORY}.git"
PAGES_WORK="$STAGE/pages"

if git ls-remote --exit-code --heads "$PAGES_URL" gh-pages >/dev/null 2>&1; then
    git clone --depth 1 --branch gh-pages "$PAGES_URL" "$PAGES_WORK"
    # Preserve any non-kmod root files, sync kmods and index.html
    rsync -a --delete "$STAGE/out/kmods/" "$PAGES_WORK/kmods/"
    cp "$STAGE/out/index.html" "$PAGES_WORK/index.html"
else
    git init "$PAGES_WORK"
    git -C "$PAGES_WORK" checkout -b gh-pages
    mkdir -p "$PAGES_WORK"
    cp -a "$STAGE/out/." "$PAGES_WORK/"
fi

cd "$PAGES_WORK"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git add -A
if git diff --cached --quiet; then
    echo "No changes to gh-pages."
else
    git commit -m "Publish signed apk kmod repo (run ${GITHUB_RUN_ID:-local})"
    git push "$PAGES_URL" gh-pages
    echo "Pushed signed kmod repo to gh-pages branch."
fi

rm -f "$ASKPASS"
