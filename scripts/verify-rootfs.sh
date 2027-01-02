#!/usr/bin/env bash
# Runs in formal build AFTER `make` completes, before creating Release.
# Verifies assembled rootfs contents and image artifacts (no secrets, 2.4G only, LuCI complete).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
cd "$OPENWRT_DIR"

ROOTFS_DIR="$(find build_dir -maxdepth 2 -type d -name 'root-qualcommax' | head -n1)"
[ -n "$ROOTFS_DIR" ] && [ -d "$ROOTFS_DIR" ] || { echo "Assembled rootfs dir not found" >&2; exit 1; }
echo "Checking assembled rootfs at: $ROOTFS_DIR"

BIN_DIR="bin/targets/qualcommax/ipq50xx"
[ -d "$BIN_DIR" ] || { echo "Target bin dir missing: $BIN_DIR" >&2; exit 1; }

FAIL=0
ok()   { echo "[OK] $*"; }
bad()  { echo "[FAIL] $*"; FAIL=1; }

# 1. Firmware BDF & ath11k firmware files
if [ -f "$ROOTFS_DIR/lib/firmware/ath11k/IPQ5018/hw1.0/board-2.bin" ]; then
    EXP="$(sha256sum "$REPO_DIR/package/ipq-wifi-cmcc_rax3000q/files/board-2.bin" | awk '{print $1}')"
    GOT="$(sha256sum "$ROOTFS_DIR/lib/firmware/ath11k/IPQ5018/hw1.0/board-2.bin" | awk '{print $1}')"
    if [ "$EXP" = "$GOT" ]; then ok "rootfs board-2.bin matches our BDF package ($GOT)"; else bad "board-2.bin mismatch: got $GOT expected $EXP"; fi
else
    bad "board-2.bin missing from rootfs"
fi
if [ ! -e "$ROOTFS_DIR/rootfs-overlay" ]; then ok "No leftover /rootfs-overlay staging dir in rootfs (postinst applied overlay)"; else bad "/rootfs-overlay leftover still present in rootfs!"; fi

for fw in q6_fw.mdt m3_fw.mdt; do
    if [ -f "$ROOTFS_DIR/lib/firmware/ath11k/IPQ5018/hw1.0/$fw" ]; then ok "firmware file $fw present"; else bad "firmware file $fw missing"; fi
done

[ ! -d "$ROOTFS_DIR/lib/firmware/ath11k/QCN6122" ] && ok "No QCN6122 (5G) firmware directory" || bad "QCN6122 firmware dir present!"
if find "$ROOTFS_DIR/lib/modules" -name '*ath11k_pci*' 2>/dev/null | grep -q .; then bad "ath11k_pci module present in rootfs!"; else ok "No ath11k_pci module in rootfs"; fi
if find "$ROOTFS_DIR/lib/modules" \( -name '*dwc3*' -o -name '*usb*core*' \) 2>/dev/null | grep -q .; then bad "USB kernel modules present in rootfs!"; else ok "No USB kernel modules in rootfs"; fi

# 2. Hostapd-only (no wpa_supplicant daemon) & no unselected daemons
[ -x "$ROOTFS_DIR/usr/sbin/hostapd" ] && ok "/usr/sbin/hostapd present" || bad "hostapd missing"
TMPSTR="$(mktemp)"
trap 'rm -f "$TMPSTR"' EXIT
if [ -x "$ROOTFS_DIR/usr/sbin/hostapd" ]; then
    strings "$ROOTFS_DIR/usr/sbin/hostapd" > "$TMPSTR" || true
    if grep -q 'ieee80211w' "$TMPSTR"; then ok "hostapd binary has PMF (ieee80211w) support"; else bad "hostapd binary lacks PMF (ieee80211w)"; fi
    if grep -q 'SAE' "$TMPSTR"; then ok "hostapd binary contains SAE strings"; else bad "hostapd binary lacks SAE strings"; fi
fi
[ ! -e "$ROOTFS_DIR/usr/sbin/wpa_supplicant" ] && ok "no /usr/sbin/wpa_supplicant" || bad "wpa_supplicant present!"
[ ! -e "$ROOTFS_DIR/usr/sbin/wpad" ] && ok "no /usr/sbin/wpad" || bad "wpad present!"
[ ! -e "$ROOTFS_DIR/usr/sbin/kresd" ] && ok "no knot-resolver kresd binary" || bad "kresd unexpectedly installed!"
[ -x "$ROOTFS_DIR/usr/sbin/nft" ] && ok "/usr/sbin/nft (nftables-json) present" || bad "nft binary missing!"
[ -x "$ROOTFS_DIR/usr/sbin/dnsmasq" ] && ok "/usr/sbin/dnsmasq present" || bad "dnsmasq missing!"
if [ -f "$ROOTFS_DIR/bin/busybox" ]; then
    strings "$ROOTFS_DIR/bin/busybox" > "$TMPSTR" 2>/dev/null || true
    for applet in mkswap swapon swapoff; do
        if grep -qx "$applet" "$TMPSTR"; then ok "busybox has $applet applet"; else bad "busybox missing $applet applet!"; fi
    done
else
    bad "busybox binary missing at $ROOTFS_DIR/bin/busybox"
fi

# 3. LuCI pages, templates, themes, ACLs, i18n, no Lua runtime
LUCI_FILES=(
    "www/cgi-bin/luci"
    "usr/share/ucode/luci/template/admin_status/index.ut"
    "usr/share/ucode/luci/template/themes/maofan/header.ut"
    "usr/share/ucode/luci/template/themes/maofan/sysauth.ut"
    "usr/share/ucode/luci/template/themes/maofan/footer.ut"
    "www/luci-static/maofan/theme.js"
    "www/luci-static/maofan/cascade.css"
    "www/luci-static/maofan/bootstrap.css"
    "www/luci-static/resources/menu-maofan.js"
    "www/luci-static/bootstrap/cascade.css"
    "www/luci-static/resources/view/status/load.js"
    "www/luci-static/resources/view/status/wireless.js"
    "www/luci-static/resources/view/network/interfaces.js"
    "www/luci-static/resources/view/network/wireless.js"
    "www/luci-static/resources/view/network/dhcp.js"
    "www/luci-static/resources/view/network/dns.js"
    "www/luci-static/resources/view/system/password.js"
    "www/luci-static/resources/view/system/flash.js"
    "www/luci-static/resources/view/firewall/zones.js"
    "www/luci-static/resources/view/package-manager.js"
    "www/luci-static/resources/protocol/pppoe.js"
    "www/luci-static/resources/protocol/dhcpv6.js"
    "etc/uci-defaults/99-rax3000q-defaults"
    "etc/init.d/thermal-guard"
    "usr/sbin/thermal-guard.sh"
    "etc/config/thermal_guard"
    "etc/config/maofan"
    "etc/sysctl.d/90-rax3000q-mem.conf"
    "etc/init.d/zram"
)
for f in "${LUCI_FILES[@]}"; do
    if [ -e "$ROOTFS_DIR/$f" ]; then ok "rootfs has $f"; else bad "rootfs missing $f"; fi
done

LMO_COUNT="$(find "$ROOTFS_DIR" -name '*.lmo' 2>/dev/null | wc -l)"
[ "$LMO_COUNT" -ge 3 ] && ok "$LMO_COUNT .lmo translation files present" || bad "Too few .lmo files ($LMO_COUNT)"

NON_LMO_LUA="$(find "$ROOTFS_DIR/usr/lib/lua" -type f ! -name '*.lmo' 2>/dev/null | head -n 5)"
[ -z "$NON_LMO_LUA" ] && ok "No legacy Lua LuCI runtime files (only .lmo translations under /usr/lib/lua)" || bad "Lua runtime files present: $NON_LMO_LUA"
if find "$ROOTFS_DIR" -name '*maofan*' 2>/dev/null | grep -E 'bin/|sbin/|init\.d/' | grep -q .; then bad "Maofan daemon/init script found in rootfs!"; else ok "Pure maofan theme only (no daemons/init scripts)"; fi

# 4. Secrets / public hygiene in rootfs configs
if grep -q "option key" "$ROOTFS_DIR/etc/config/wireless" 2>/dev/null; then bad "wireless key pre-populated in rootfs!"; else ok "No Wi-Fi key in image default /etc/config/wireless"; fi
if [ -f "$ROOTFS_DIR/etc/shadow" ]; then
    ROOT_HASH="$(awk -F: '/^root:/{print $2}' "$ROOTFS_DIR/etc/shadow")"
    case "$ROOT_HASH" in
        ""|"!"|"*"|"!!") ok "Root password field is empty/locked in image (no baked hash)" ;;
        *) bad "Unexpected root password hash baked into image shadow!" ;;
    esac
fi

# 5. Apk keys for signed kmod repo
if ls "$ROOTFS_DIR"/etc/apk/keys/*.pem >/dev/null 2>&1 || ls "$ROOTFS_DIR"/etc/apk/keys/* >/dev/null 2>&1; then
    ok "apk trust keys installed in /etc/apk/keys/ ($(ls "$ROOTFS_DIR/etc/apk/keys" | tr '\n' ' '))"
else
    bad "No apk keys found in /etc/apk/keys/"
fi

# 6. Firmware image files present
factory="$(ls -1 "$BIN_DIR"/*-factory.ubi 2>/dev/null | head -n1 || true)"
sysup="$(ls -1 "$BIN_DIR"/*-sysupgrade.bin 2>/dev/null | head -n1 || true)"
if [ -n "$factory" ] && [ -s "$factory" ]; then
    magic="$(dd if="$factory" bs=4 count=1 2>/dev/null)"
    [ "$magic" = "UBI#" ] && ok "factory.ubi starts with UBI# ($(basename "$factory"))" || bad "factory.ubi missing UBI# magic"
    fsize="$(stat -c%s "$factory")"
    echo "factory.ubi size: $fsize bytes"
    [ "$fsize" -lt 52428800 ] || bad "factory.ubi exceeds 50 MiB U-Boot RAM safety limit!"
else
    bad "factory.ubi not found in $BIN_DIR"
fi
if [ -n "$sysup" ] && [ -s "$sysup" ]; then
    ok "sysupgrade.bin present ($(basename "$sysup"), $(stat -c%s "$sysup") bytes)"
else
    bad "sysupgrade.bin not found in $BIN_DIR"
fi

# Verify workflow extra_packages are present in built rootfs manifest
if [ -n "${EXTRA_PACKAGES:-}" ]; then
    MANIFEST_FILE="$(ls -1 "$BIN_DIR"/*.manifest 2>/dev/null | head -n1 || true)"
    if [ -n "$MANIFEST_FILE" ] && [ -s "$MANIFEST_FILE" ]; then
        for tok in $(echo "$EXTRA_PACKAGES" | tr '\n' ' '); do
            case "$tok" in
                -*|"") continue ;;
            esac
            if grep -q "$tok" "$MANIFEST_FILE" 2>/dev/null; then
                ok "extra_packages token '$tok' found in built rootfs manifest"
            else
                bad "extra_packages token '$tok' NOT found in manifest $MANIFEST_FILE"
            fi
        done
    else
        bad "Cannot verify extra_packages: manifest file not found in $BIN_DIR"
    fi
fi

if [ "$FAIL" -ne 0 ]; then
    echo "ROOTFS / IMAGE VERIFICATION FAILED!" >&2
    exit 1
fi
echo "ROOTFS AND IMAGE VERIFICATION PASSED."
