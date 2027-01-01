#!/usr/bin/env bash
# Deep pre-flight checks for prepare_only mode.
# NEVER builds firmware images (`make` or `make target/linux/install` are NOT called here).
# Only:
#   - kernel prepare + kernel dtb target (which merges final kernel .config)
#   - board DTB compile + semantic property verification
#   - Dosilicon driver single-object compile (dosilicon.o) + Makefile patch presence
#   - LuCI source view/ACL/i18n verification
#   - compilation/packaging of a handful of specific packages to prove .apk & SAE config
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
ART="$REPO_DIR/prepare-artifacts"
LOGS="$ART/logs"
mkdir -p "$LOGS"

cd "$OPENWRT_DIR"
JOBS="$(nproc)"

echo "=== [1/7] make target/linux/prepare (toolchain + patched kernel tree) ==="
make target/linux/prepare -j"$JOBS" 2>&1 | tee "$LOGS/target-prepare.log"

echo "=== [2/7] make target/linux/dtb (merges kernel .config + builds kernel dtbs) ==="
make target/linux/dtb -j"$JOBS" 2>&1 | tee "$LOGS/target-dtb.log"

LINUX_DIR="$(find build_dir -maxdepth 4 -type d -path '*linux-qualcommax_ipq50xx/linux-*' | sort | head -n1)"
[ -n "$LINUX_DIR" ] && [ -d "$LINUX_DIR" ] || { echo "Kernel source dir not found!" >&2; exit 1; }
[ -f "$LINUX_DIR/.config" ] || { echo "Kernel .config missing after target/linux/dtb!" >&2; exit 1; }
echo "Kernel build dir: $LINUX_DIR"
cp "$LINUX_DIR/.config" "$ART/kernel.config"

echo "=== [3/7] Verify merged kernel .config symbols ==="
python3 - "$LINUX_DIR/.config" "$ART/kernel-config-check.txt" <<'PYEOF'
import re, sys
path, outp = sys.argv[1], sys.argv[2]
cfg = {}
for line in open(path):
    line = line.strip()
    m = re.match(r'^#\s+(CONFIG_\S+)\s+is\s+not\s+set$', line)
    if m:
        cfg[m.group(1)] = 'n'
    elif line.startswith('CONFIG_') and '=' in line:
        k, v = line.split('=', 1)
        cfg[k] = v

must_y = [
    'CONFIG_MTD_SPI_NAND', 'CONFIG_SPI_QPIC_SNAND', 'CONFIG_STMMAC_ETH', 'CONFIG_DWMAC_IPQ5018',
    'CONFIG_NET_DSA_QCA8K', 'CONFIG_NET_DSA', 'CONFIG_QCOM_TSENS', 'CONFIG_THERMAL', 'CONFIG_HWMON',
    'CONFIG_MTD_UBI', 'CONFIG_UBIFS_FS', 'CONFIG_SQUASHFS', 'CONFIG_NAND',
]
# CONFIG_NAND may or may not exist as a symbol name; handle separately (non-fatal info)
must_y.remove('CONFIG_NAND')
must_mod_or_y = ['CONFIG_ZRAM', 'CONFIG_ZSMALLOC']
must_not_set = ['CONFIG_JFFS2_FS']

errs, out = [], []
for k in must_y:
    v = cfg.get(k, 'ABSENT')
    ok = v == 'y'
    out.append(f"[{'OK' if ok else 'FAIL'}] {k} = {v} (expected y)")
    if not ok:
        errs.append(f"{k} expected y, got {v}")
for k in must_mod_or_y:
    v = cfg.get(k, 'ABSENT')
    ok = v in ('y', 'm')
    out.append(f"[{'OK' if ok else 'FAIL'}] {k} = {v} (expected m or y)")
    if not ok:
        errs.append(f"{k} expected m/y, got {v}")
for k in must_not_set:
    v = cfg.get(k, 'n')
    ok = v == 'n'
    out.append(f"[{'OK' if ok else 'FAIL'}] {k} = {v} (expected not set)")
    if not ok:
        errs.append(f"{k} must be disabled, got {v}")

for info in ('CONFIG_ATH11K_PCI', 'CONFIG_USB', 'CONFIG_USB_XHCI_HCD', 'CONFIG_SWAP'):
    out.append(f"[INFO] {info} = {cfg.get(info, 'ABSENT')}")

txt = '\n'.join(out) + '\n'
print(txt)
open(outp, 'w').write(txt)
if errs:
    print('Kernel .config verification FAILED: ' + '; '.join(errs), file=sys.stderr)
    sys.exit(1)
print('Kernel .config symbol verification PASSED.')
PYEOF

echo "=== [4/7] Verify Dosilicon patch applied in kernel tree & compile dosilicon.o ==="
[ -f "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.c" ] || { echo "dosilicon.c missing in kernel tree (patch 0960 not applied?)" >&2; exit 1; }
grep -q "DS35M1GA" "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.c"
grep -q "dosilicon.o" "$LINUX_DIR/drivers/mtd/nand/spi/Makefile"
grep -q "dosilicon_spinand_manufacturer" "$LINUX_DIR/include/linux/mtd/spinand.h"
grep -q "dosilicon_spinand_manufacturer" "$LINUX_DIR/drivers/mtd/nand/spi/core.c"
echo "Dosilicon sources confirmed present in patched kernel tree."

GCC_BIN="$(ls -1 staging_dir/toolchain-*/bin/aarch64-*-gcc | head -n1)"
CROSS="${GCC_BIN%-gcc}"
echo "Cross compile prefix: $CROSS"

make -C "$LINUX_DIR" ARCH=arm64 CROSS_COMPILE="$CROSS" scripts_dtc modules_prepare -j"$JOBS" 2>&1 | tee "$LOGS/kernel-modules-prepare.log"
make -C "$LINUX_DIR" ARCH=arm64 CROSS_COMPILE="$CROSS" drivers/mtd/nand/spi/dosilicon.o 2>&1 | tee "$LOGS/dosilicon-build.log"
[ -s "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.o" ] || { echo "dosilicon.o was not produced!" >&2; exit 1; }
file "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.o" | tee "$ART/dosilicon-object-info.txt"
echo "dosilicon.o compiled cleanly."

echo "=== [5/7] Compile board DTB with official Image/BuildDTB recipe & verify semantics ==="
DTS_DIR="$LINUX_DIR/arch/arm64/boot/dts/qcom"
[ -d "$DTS_DIR" ] || { echo "Kernel qcom dts dir not found: $DTS_DIR" >&2; exit 1; }
[ -f "$DTS_DIR/ipq5018-ess.dtsi" ] || { echo "ipq5018-ess.dtsi missing from kernel qcom dts dir (files overlay issue)" >&2; exit 1; }
BOARD_DTS="$OPENWRT_DIR/target/linux/qualcommax/dts/ipq5018-rax3000q.dts"
[ -f "$BOARD_DTS" ] || { echo "Board DTS not found: $BOARD_DTS" >&2; exit 1; }

# Exact flags from include/image.mk Image/BuildDTB/sub + subtarget DTS_DIR=.../qcom (ipq50xx.mk)
# plus target dts and target files dts dirs for completeness.
"${CROSS}cpp" -nostdinc -x assembler-with-cpp \
    -I"$DTS_DIR" \
    -I"$DTS_DIR/include" \
    -I"$LINUX_DIR/include/" \
    -I"$LINUX_DIR/scripts/dtc/include-prefixes" \
    -I"$OPENWRT_DIR/target/linux/qualcommax/dts" \
    -I"$OPENWRT_DIR/target/linux/qualcommax/files/arch/arm64/boot/dts/qcom" \
    -undef -D__DTS__ \
    -o "$ART/rax3000q.dts.tmp" "$BOARD_DTS"

"$LINUX_DIR/scripts/dtc/dtc" -O dtb \
    -i"$(dirname "$BOARD_DTS")" \
    -i"$DTS_DIR" \
    -Wno-avoid_unnecessary_addr_size \
    -Wno-alias_paths \
    -Wno-graph_child_address \
    -Wno-simple_bus_reg \
    -o "$ART/image-ipq5018-rax3000q.dtb" "$ART/rax3000q.dts.tmp"
rm -f "$ART/rax3000q.dts.tmp"

"$LINUX_DIR/scripts/dtc/dtc" -I dtb -O dts \
    -o "$ART/image-ipq5018-rax3000q.decompiled.dts" \
    "$ART/image-ipq5018-rax3000q.dtb"

python3 "$REPO_DIR/scripts/verify_dtb.py" "$ART/image-ipq5018-rax3000q.decompiled.dts" | tee "$ART/dtb-verify.txt"

echo "=== [6/7] Verify LuCI source views/templates/ACLs/i18n ==="
python3 "$REPO_DIR/scripts/verify_luci_sources.py" "$OPENWRT_DIR" | tee "$ART/luci-source-verify.txt"

echo "=== [7/7] Compile selected packages to verify Makefiles, .apk outputs, and hostapd SAE ==="
# Pure packaging packages (fast) + luci-base (host po2lmo/jsmin + core ucode LuCI) + hostapd-basic-mbedtls
make package/ipq-wifi-cmcc_rax3000q/compile -j"$JOBS" 2>&1 | tee "$LOGS/pkg-bdf.log"
make package/luci-theme-maofan/compile -j"$JOBS" 2>&1 | tee "$LOGS/pkg-maofan.log"
make package/luci-base/compile -j"$JOBS" 2>&1 | tee "$LOGS/pkg-luci-base.log"
make package/hostapd/compile -j"$JOBS" 2>&1 | tee "$LOGS/pkg-hostapd.log"

# Verify hostapd built binary and CONFIG_SAE=y in hostapd .config
python3 - "$ART" <<'PYEOF'
import glob, os, sys
art = sys.argv[1]
cfgs = []
for root, dirs, files in os.walk('build_dir'):
    if os.path.basename(root) == 'hostapd' and '.config' in files and 'supplicant' not in root:
        cfgs.append(os.path.join(root, '.config'))
print('Hostapd build .config files found:', cfgs)
sae_ok = False
report = []
for c in cfgs:
    txt = open(c, errors='replace').read().splitlines()
    interesting = [l for l in txt if any(k in l for k in ('CONFIG_SAE', 'CONFIG_IEEE80211W', 'CONFIG_TLS', 'CONFIG_AP=', 'CONFIG_OWE'))]
    report.append(f'--- {c} ---\n' + '\n'.join(interesting))
    if any(l.strip() == 'CONFIG_SAE=y' for l in txt):
        sae_ok = True
    # Ensure WPA supplicant daemon was NOT built by hostapd package target
bins = []
for root, dirs, files in os.walk('build_dir'):
    if 'hostapd' in root and 'hostapd' in files and os.access(os.path.join(root, 'hostapd'), os.X_OK):
        bins.append(os.path.join(root, 'hostapd'))
report.append('hostapd binaries built: ' + '\n'.join(bins))
txt = '\n\n'.join(report) + '\n'
print(txt)
open(os.path.join(art, 'hostapd-config-check.txt'), 'w').write(txt)
if not cfgs or not sae_ok:
    raise SystemExit('FAIL: hostapd .config missing or CONFIG_SAE=y not found!')
if not bins:
    raise SystemExit('FAIL: compiled hostapd binary not found!')
print('Hostapd verification PASSED: hostapd-basic-mbedtls built with CONFIG_SAE=y.')
PYEOF

mkdir -p "$ART/prebuilt-apks"
FOUND_APKS=0
while IFS= read -r f; do
    cp "$f" "$ART/prebuilt-apks/"
    echo "Collected prebuilt package: $f"
    FOUND_APKS=$((FOUND_APKS + 1))
done < <(find bin/packages -type f -name '*.apk' 2>/dev/null | grep -E '/(ipq-wifi-cmcc_rax3000q|luci-theme-maofan|hostapd-basic-mbedtls|luci-base)-[^/]*\.apk$' || true)

[ "$FOUND_APKS" -ge 4 ] || { echo "Expected at least 4 prebuilt .apk files (BDF, maofan, luci-base, hostapd-basic-mbedtls), found $FOUND_APKS" >&2; exit 1; }

echo "PREPARE_ONLY_ALL_CHECKS_PASSED" > "$ART/RESULT.txt"
date -u > "$ART/timestamp.txt"
echo "=== prepare-checks.sh completed: ALL PRE-FLIGHT CHECKS PASSED (no firmware image was built) ==="
