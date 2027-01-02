#!/usr/bin/env bash
# Fetch pinned OpenWrt main + pinned feeds, apply board patches, vendor packages/overlay,
# seed .config and run defconfig + strict verification.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
OPENWRT_SHA="dc90bac4ce4525d56c87a16a49ea81c9a59a40aa"
PKG_FEED_SHA="239931a05db436c129b508d421ab9aa385953b01"
LUCI_FEED_SHA="9e20a76d20622946096bccacbe4557ddcc2adcd2"
EXTRA_PACKAGES="${EXTRA_PACKAGES:-}"

echo "=== prepare-source: repo=$REPO_DIR openwrt=$OPENWRT_DIR sha=$OPENWRT_SHA ==="

retry() {
    local n=0
    until "$@"; do
        n=$((n + 1))
        if [ "$n" -ge 4 ]; then
            echo "Command failed after $n attempts: $*" >&2
            return 1
        fi
        echo "Attempt $n failed, retrying in $((n * 10))s..." >&2
        sleep $((n * 10))
    done
}

# 1. Clone/fetch exact pinned OpenWrt commit
if [ ! -d "$OPENWRT_DIR/.git" ]; then
    mkdir -p "$OPENWRT_DIR"
    git -C "$OPENWRT_DIR" init
    git -C "$OPENWRT_DIR" remote add origin https://github.com/openwrt/openwrt.git
fi
cd "$OPENWRT_DIR"
git config core.autocrlf false

CUR_HEAD="$(git rev-parse HEAD 2>/dev/null || true)"
if [ "$CUR_HEAD" != "$OPENWRT_SHA" ]; then
    # Check if already fetched object exists locally
    if ! git cat-file -e "${OPENWRT_SHA}^{commit}" 2>/dev/null; then
        retry git -c protocol.version=2 fetch --depth 1 origin "$OPENWRT_SHA"
    fi
    git checkout --detach "$OPENWRT_SHA"
fi
git reset --hard "$OPENWRT_SHA"
git clean -fdx -e dl -e .ccache -e private-key.pem -e public-key.pem
[ "$(git rev-parse HEAD)" = "$OPENWRT_SHA" ] || { echo "Wrong OpenWrt HEAD"; exit 1; }

# 2. Apply board patches (strict git apply check)
for p in "$REPO_DIR"/patches/*.patch; do
    echo "Applying patch: $p"
    git apply --check -p1 "$p"
    git apply -p1 "$p"
done

# 3. Copy target-overlay (kernel patches, etc.) and local packages and rootfs overlay
cp -a "$REPO_DIR/target-overlay/." "$OPENWRT_DIR/"
cp -a "$REPO_DIR/package/ipq-wifi-cmcc_rax3000q" "$OPENWRT_DIR/package/"
rm -rf "$OPENWRT_DIR/package/luci-theme-maofan"
cp -a "$REPO_DIR/package/luci-theme-maofan" "$OPENWRT_DIR/package/"
rm -rf "$OPENWRT_DIR/files"
cp -a "$REPO_DIR/files" "$OPENWRT_DIR/files"

chmod 0755 "$OPENWRT_DIR"/files/etc/init.d/* \
           "$OPENWRT_DIR"/files/etc/uci-defaults/* \
           "$OPENWRT_DIR"/files/usr/sbin/* \
           "$OPENWRT_DIR"/package/luci-theme-maofan/root/etc/uci-defaults/* 2>/dev/null || true
chmod 0644 "$OPENWRT_DIR/files/etc/config/wireless" "$OPENWRT_DIR/files/etc/config/thermal_guard"

# Verify kernel patch 0960 does not collide with any existing patch number/prefix
if ls target/linux/qualcommax/patches-6.18/0960-*.patch | wc -l | grep -qv '^1$'; then
    echo "Patch 0960 collision detected!" >&2
    exit 1
fi

# 4. Minimal pinned feeds (packages + luci only)
cat > feeds.conf <<EOF
src-git packages https://github.com/openwrt/packages.git^${PKG_FEED_SHA}
src-git luci https://github.com/openwrt/luci.git^${LUCI_FEED_SHA}
EOF

retry ./scripts/feeds update -a
./scripts/feeds install -a

# Verify feed checkouts are at exact pinned SHAs
PKGS_HEAD="$(git -C feeds/packages rev-parse HEAD)"
LUCI_HEAD="$(git -C feeds/luci rev-parse HEAD)"
echo "feeds/packages HEAD: $PKGS_HEAD (expected $PKG_FEED_SHA)"
echo "feeds/luci     HEAD: $LUCI_HEAD (expected $LUCI_FEED_SHA)"
[ "$PKGS_HEAD" = "$PKG_FEED_SHA" ] || { echo "packages feed SHA mismatch!"; exit 1; }
[ "$LUCI_HEAD" = "$LUCI_FEED_SHA" ] || { echo "luci feed SHA mismatch!"; exit 1; }

# 5. Seed .config (+ optional extra_packages from workflow input)
cp "$REPO_DIR/configs/seed.config" .config

if [ -n "$EXTRA_PACKAGES" ]; then
    # Sanitize strictly: only package tokens with letters, digits, ., _, +, - separated by spaces/newlines
    NORMALIZED="$(echo "$EXTRA_PACKAGES" | tr '\n' ' ' | tr -s '[:space:]' ' ')"
    for tok in $NORMALIZED; do
        case "$tok" in
            *[!A-Za-z0-9._+-]*|""|"-" )
                echo "Unsafe token in extra_packages rejected: $tok" >&2
                exit 1
                ;;
        esac
        case "$tok" in
            -*)
                pkg="${tok#-}"
                echo "# CONFIG_PACKAGE_${pkg} is not set" >> .config
                echo "extra_packages: disable $pkg"
                ;;
            *)
                echo "CONFIG_PACKAGE_${tok}=y" >> .config
                echo "extra_packages: enable $tok"
                ;;
        esac
    done
fi

# Record requested extra_packages tokens for post-defconfig survival checks
rm -f "$REPO_DIR/.extra-enabled.tmp" "$REPO_DIR/.extra-disabled.tmp"
if [ -n "$EXTRA_PACKAGES" ]; then
    for tok in $(echo "$EXTRA_PACKAGES" | tr '\n' ' ' | tr -s '[:space:]' ' '); do
        case "$tok" in
            -*) echo "${tok#-}" >> "$REPO_DIR/.extra-disabled.tmp" ;;
            "") ;;
            *) echo "$tok" >> "$REPO_DIR/.extra-enabled.tmp" ;;
        esac
    done
fi

# 6. defconfig and strict config verification
make defconfig

# Verify every requested extra_packages token survived make defconfig
if [ -f "$REPO_DIR/.extra-enabled.tmp" ]; then
    while read -r ep; do
        [ -z "$ep" ] && continue
        if grep -q "^CONFIG_PACKAGE_${ep}=y\$" .config; then
            echo "extra_packages check OK: CONFIG_PACKAGE_${ep}=y"
        else
            echo "ERROR: extra_packages package '$ep' did NOT survive make defconfig as =y (package name invalid or missing dependency)!" >&2
            exit 1
        fi
    done < "$REPO_DIR/.extra-enabled.tmp"
    rm -f "$REPO_DIR/.extra-enabled.tmp"
fi
if [ -f "$REPO_DIR/.extra-disabled.tmp" ]; then
    while read -r dp; do
        [ -z "$dp" ] && continue
        if grep -q "^CONFIG_PACKAGE_${dp}=y\$" .config || grep -q "^CONFIG_PACKAGE_${dp}=m\$" .config; then
            echo "ERROR: extra_packages disable '$dp' still enabled after defconfig!" >&2
            exit 1
        fi
    done < "$REPO_DIR/.extra-disabled.tmp"
    rm -f "$REPO_DIR/.extra-disabled.tmp"
fi
./scripts/diffconfig.sh > "$REPO_DIR/diffconfig.out" || true

mkdir -p "$REPO_DIR/prepare-artifacts"
mv "$REPO_DIR/diffconfig.out" "$REPO_DIR/prepare-artifacts/diffconfig.txt"
python3 "$REPO_DIR/scripts/verify_config.py" "$OPENWRT_DIR/.config" "$REPO_DIR/prepare-artifacts" "$OPENWRT_DIR/tmp/.config-package.in"
python3 "$REPO_DIR/scripts/verify_bdf.py" "$REPO_DIR/package/ipq-wifi-cmcc_rax3000q/files/board-2.bin"

# 7. Ensure key packages exist in generated Kconfig metadata (tmp/.config-package.in)
echo "Checking tmp/.config-package.in entries for key packages:"
for sym in ipq-wifi-cmcc_rax3000q luci-theme-maofan luci-app-package-manager \
           hostapd-basic-mbedtls kmod-ath11k-ahb zram-swap \
           luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn luci-i18n-package-manager-zh-cn; do
    if ! grep -q "config PACKAGE_${sym}\$" tmp/.config-package.in; then
        echo "ERROR: config PACKAGE_${sym} missing from tmp/.config-package.in" >&2
        exit 1
    fi
    echo "  found config PACKAGE_${sym}"
done
echo "All package metadata checks passed."

cp .config "$REPO_DIR/prepare-artifacts/full.config"
cat feeds.conf > "$REPO_DIR/prepare-artifacts/feeds.conf.used"
git rev-parse HEAD > "$REPO_DIR/prepare-artifacts/openwrt-revision.txt"
echo "$OPENWRT_SHA" > "$REPO_DIR/prepare-artifacts/openwrt-pinned-sha.txt"

echo "=== prepare-source.sh completed successfully ==="
