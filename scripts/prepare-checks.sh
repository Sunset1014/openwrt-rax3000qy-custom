#!/usr/bin/env bash
# Deep pre-flight checks for prepare_only mode.
# NEVER builds firmware images / rootfs (`make`, `make target/install` and
# `make target/linux/install` are NEVER called here). Kernel target compile
# (`make target/linux/compile`) is run only to produce vmlinux + Module.symvers
# so kernel-module package modpost checks can run against real symbols.
# Explicitly builds host tools & cross toolchain first (phony target/linux/prepare does
# NOT pull them in automatically on a fresh tree).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OPENWRT_DIR="${OPENWRT_DIR:-$HOME/openwrt}"
ART="$REPO_DIR/prepare-artifacts"
LOGS="$ART/logs"
mkdir -p "$LOGS"

on_error() {
    local rc=$?
    echo "==================================================================" >&2
    echo "prepare-checks.sh FAILED (exit $rc). Collecting OpenWrt internal logs..." >&2
    if [ -d "$OPENWRT_DIR/logs" ]; then
        rm -rf "$ART/openwrt-build-logs"
        cp -a "$OPENWRT_DIR/logs" "$ART/openwrt-build-logs" || true
        echo "--- Newest files in $OPENWRT_DIR/logs ---" >&2
        find "$OPENWRT_DIR/logs" -type f -printf '%T@ %p\n' 2>/dev/null | sort -nr | head -n 8 | cut -d' ' -f2- | while read -r lf; do
            echo "=== TAIL of $lf ===" >&2
            tail -n 120 "$lf" >&2 || true
        done
    fi
    # Copy any partial packages/reports even on failure
    ls -la "$ART" >&2 || true
    exit "$rc"
}
trap on_error ERR

cd "$OPENWRT_DIR"
JOBS="$(nproc)"

echo "=== [1/8] make tools/compile (host build tools) ==="
make tools/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/tools-compile.log"

echo "=== [2/8] make toolchain/compile (cross gcc/binutils/libc toolchain) ==="
make toolchain/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/toolchain-compile.log"

echo "=== [3/8] make target/linux/download & target/linux/prepare (kernel unpack + all patches incl 0960) ==="
make target/linux/download V=s 2>&1 | tee "$LOGS/target-download.log"
make target/linux/prepare -j"$JOBS" V=s 2>&1 | tee "$LOGS/target-prepare.log"

echo "=== [4/8] make target/linux/dtb (merges final kernel .config + compiles kernel dtbs) ==="
make target/linux/dtb -j"$JOBS" V=s 2>&1 | tee "$LOGS/target-dtb.log"

LINUX_DIR="$(find build_dir -maxdepth 4 -type d -path '*linux-qualcommax_ipq50xx/linux-*' | sort | head -n1)"
[ -n "$LINUX_DIR" ] && [ -d "$LINUX_DIR" ] || { echo "Kernel source dir not found!" >&2; false; }
[ -f "$LINUX_DIR/.config" ] || { echo "Kernel .config missing after target/linux/dtb!" >&2; false; }
echo "Kernel build dir: $LINUX_DIR"
cp "$LINUX_DIR/.config" "$ART/kernel.config"

echo "=== [5/8] Verify merged kernel .config symbols ==="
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
    'CONFIG_MTD_UBI', 'CONFIG_UBIFS_FS', 'CONFIG_SQUASHFS',
]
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

echo "=== [6/8] Verify Dosilicon patch applied in kernel tree & compile dosilicon.o + compile board DTB ==="
[ -f "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.c" ] || { echo "dosilicon.c missing in kernel tree (patch 0960 not applied?)" >&2; false; }
grep -q "DS35M1GA" "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.c"
grep -q "dosilicon.o" "$LINUX_DIR/drivers/mtd/nand/spi/Makefile"
grep -q "dosilicon_spinand_manufacturer" "$LINUX_DIR/include/linux/mtd/spinand.h"
grep -q "dosilicon_spinand_manufacturer" "$LINUX_DIR/drivers/mtd/nand/spi/core.c"
echo "Dosilicon sources confirmed present in patched kernel tree."

GCC_BIN=""
for g in "$OPENWRT_DIR"/staging_dir/toolchain-*/bin/aarch64-openwrt-linux-gcc; do
    if [ -x "$g" ]; then GCC_BIN="$g"; break; fi
done
[ -n "$GCC_BIN" ] || { echo "Cross gcc aarch64-openwrt-linux-gcc not found!" >&2; false; }
# CROSS_COMPILE must be absolute path prefix WITH trailing '-' (kernel appends gcc/cpp directly)
CROSS="$(cd "$(dirname "$GCC_BIN")" && pwd)/$(basename "${GCC_BIN%-gcc}")-"
[ -x "${CROSS}gcc" ] || { echo "Cross gcc not executable at ${CROSS}gcc" >&2; false; }
CPP_BIN="${CROSS}cpp"
[ -x "$CPP_BIN" ] || CPP_BIN="${CROSS}musl-cpp"
[ -x "$CPP_BIN" ] || { echo "Cross cpp not found for prefix $CROSS" >&2; false; }
echo "Cross CROSS_COMPILE prefix: $CROSS (cpp=$CPP_BIN)"

make -C "$LINUX_DIR" ARCH=arm64 CROSS_COMPILE="$CROSS" modules_prepare scripts_dtc -j"$JOBS" 2>&1 | tee "$LOGS/kernel-modules-prepare.log"
make -C "$LINUX_DIR" ARCH=arm64 CROSS_COMPILE="$CROSS" drivers/mtd/nand/spi/dosilicon.o 2>&1 | tee "$LOGS/dosilicon-build.log"
[ -s "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.o" ] || { echo "dosilicon.o was not produced!" >&2; false; }
file "$LINUX_DIR/drivers/mtd/nand/spi/dosilicon.o" | tee "$ART/dosilicon-object-info.txt"
echo "dosilicon.o compiled cleanly."

DTS_DIR="$LINUX_DIR/arch/arm64/boot/dts/qcom"
[ -d "$DTS_DIR" ] || { echo "Kernel qcom dts dir not found: $DTS_DIR" >&2; false; }
[ -f "$DTS_DIR/ipq5018-ess.dtsi" ] || { echo "ipq5018-ess.dtsi missing from kernel qcom dts dir (files overlay issue)" >&2; false; }
BOARD_DTS="$OPENWRT_DIR/target/linux/qualcommax/dts/ipq5018-rax3000q.dts"
[ -f "$BOARD_DTS" ] || { echo "Board DTS not found: $BOARD_DTS" >&2; false; }

# Exact flags from include/image.mk Image/BuildDTB/sub + subtarget DTS_DIR=.../qcom (ipq50xx.mk)
"$CPP_BIN" -nostdinc -x assembler-with-cpp \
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
    -Wno-interrupt_provider \
    -Wno-unique_unit_address \
    -Wno-unit_address_vs_reg \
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

echo "=== [7/9] Verify LuCI source views/templates/ACLs/i18n ==="
python3 "$REPO_DIR/scripts/verify_luci_sources.py" "$OPENWRT_DIR" | tee "$ART/luci-source-verify.txt"

echo "=== [8/9] Compile kernel image/modules to generate Module.symvers (NO rootfs/image packaging) ==="
make target/linux/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/target-linux-compile.log"
[ -s "$LINUX_DIR/Module.symvers" ] || { echo "Module.symvers missing/empty after target/linux/compile!" >&2; false; }
cp "$LINUX_DIR/arch/arm64/boot/Image" "$ART/kernel-Image" 2>/dev/null || true
echo "Kernel compiled, Module.symvers generated ($(wc -l < "$LINUX_DIR/Module.symvers") symbols)."

echo "=== [9/9] Compile selected packages to verify Makefiles, .apk outputs, and hostapd SAE ==="
make package/ipq-wifi-cmcc_rax3000q/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/pkg-bdf.log"
make package/luci-theme-maofan/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/pkg-maofan.log"
make package/luci-base/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/pkg-luci-base.log"
make package/hostapd/compile -j"$JOBS" V=s 2>&1 | tee "$LOGS/pkg-hostapd.log"

python3 - "$ART" "$LOGS/pkg-hostapd.log" <<'PYEOF'
import glob
import os
import re
import subprocess
import sys

art, build_log = sys.argv[1], sys.argv[2]

# 1. Verify exact C preprocessor flags passed to gcc on compile lines (-D flags are ground truth, immune to string merging/LTO)
log_lines = open(build_log, encoding='utf-8', errors='replace').read().splitlines()
gcc_lines = [l for l in log_lines if 'gcc' in l and '-c -o' in l]
all_defs = set()
for l in gcc_lines:
    for m in re.findall(r'(-D\S+)', l):
        all_defs.add(m)

has_sae_flag = '-DCONFIG_SAE' in all_defs
has_tls_mbedtls_flag = '-DCONFIG_TLS_MBEDTLS' in all_defs
sae_obj_compiled = any('/sae.o' in l for l in gcc_lines)
sae_obj_files = []
for root, dirs, files in os.walk('build_dir'):
    if 'hostapd-basic-mbedtls' in root and 'sae.o' in files:
        p = os.path.join(root, 'sae.o')
        if os.path.getsize(p) > 0:
            sae_obj_files.append(p)

# 2. Locate installed hostapd binary in package staging (.pkgdir) and confirm no wpa_supplicant installed
pkg_sbin_dirs = []
for root, dirs, files in os.walk('build_dir'):
    if root.endswith('usr/sbin') and '.pkgdir' in root and 'hostapd-basic-mbedtls' in root:
        pkg_sbin_dirs.append(root)
pkgdir_sbin = pkg_sbin_dirs[0] if pkg_sbin_dirs else None
hostapd_in_pkg = os.path.join(pkgdir_sbin, 'hostapd') if pkgdir_sbin else None
wpa_supp_in_pkg = os.path.join(pkgdir_sbin, 'wpa_supplicant') if pkgdir_sbin else None
pkg_has_hostapd = bool(hostapd_in_pkg and os.path.isfile(hostapd_in_pkg))
pkg_has_supp = bool(wpa_supp_in_pkg and os.path.exists(wpa_supp_in_pkg))

# 3. Dynamic library linkage of compiled hostapd binary
bin_path = hostapd_in_pkg if pkg_has_hostapd else None
if not bin_path:
    bins = []
    for root, dirs, files in os.walk('build_dir'):
        if 'hostapd-basic-mbedtls' in root and os.path.basename(root) == 'hostapd' and 'hostapd' in files:
            if '.pkgdir' not in root and 'ipkg' not in root and 'apk-' not in root:
                p = os.path.join(root, 'hostapd')
                if os.path.isfile(p) and os.access(p, os.X_OK):
                    bins.append(p)
    bin_path = sorted(bins, key=len)[0] if bins else None

needed_str = ''
has_mbedtls = False
has_openssl = False
if bin_path:
    rds = sorted(glob.glob('staging_dir/toolchain-*/bin/aarch64-openwrt-linux-readelf'))
    readelf_bin = rds[0] if rds else 'readelf'
    re_out = subprocess.run([readelf_bin, '-d', bin_path], capture_output=True, text=True, check=True).stdout
    needed_str = '\n'.join(l.strip() for l in re_out.splitlines() if 'NEEDED' in l)
    has_mbedtls = ('libmbedcrypto' in needed_str or 'libmbedtls' in needed_str)
    has_openssl = ('libssl.so' in needed_str or 'libcrypto.so' in needed_str)

report = (
    f'gcc compile lines checked: {len(gcc_lines)}\n'
    f'-DCONFIG_SAE passed: {has_sae_flag}\n'
    f'-DCONFIG_TLS_MBEDTLS passed: {has_tls_mbedtls_flag}\n'
    f'sae.o compiled on cmdline: {sae_obj_compiled}, sae.o files on disk: {sae_obj_files[:3]}\n'
    f'package .pkgdir usr/sbin: {pkgdir_sbin}\n'
    f'package installs hostapd: {pkg_has_hostapd}, package installs wpa_supplicant: {pkg_has_supp}\n'
    f'hostapd binary: {bin_path}\n'
    f'NEEDED libraries:\n{needed_str}\n'
    f'has mbedtls NEEDED libs: {has_mbedtls}, has openssl NEEDED libs: {has_openssl}\n'
)
print(report)
open(os.path.join(art, 'hostapd-config-check.txt'), 'w').write(report)
if not (has_sae_flag and has_tls_mbedtls_flag and sae_obj_compiled and sae_obj_files
        and pkg_has_hostapd and not pkg_has_supp and has_mbedtls and not has_openssl):
    raise SystemExit('FAIL: hostapd SAE/mbedtls build flag or packaging verification failed!')
print('Hostapd verification PASSED: SAE (-DCONFIG_SAE + sae.o) + PMF (unconditional in hostap) + mbedtls TLS, hostapd-only package!')
PYEOF'
import glob
import os
import subprocess
import sys

art = sys.argv[1]
bins = []
for root, dirs, files in os.walk('build_dir'):
    if 'hostapd-basic-mbedtls' in root and os.path.basename(root) == 'hostapd' and 'hostapd' in files:
        if '.pkgdir' not in root and 'ipkg' not in root and 'apk-' not in root:
            p = os.path.join(root, 'hostapd')
            if os.path.isfile(p) and os.access(p, os.X_OK):
                bins.append(p)
print('Candidate compiled hostapd binaries:', bins)
if not bins:
    raise SystemExit('FAIL: compiled hostapd binary not found in build_dir!')

bin_path = sorted(bins, key=len)[0]
strings_out = subprocess.run(['strings', bin_path], capture_output=True, text=True, check=True).stdout.splitlines()
str_set = set(strings_out)
# hostap config_file.c compiles these os_strcmp key strings ONLY under #ifdef CONFIG_IEEE80211W / #ifdef CONFIG_SAE
has_pmf = 'ieee80211w' in str_set
has_sae = 'sae_password' in str_set

rds = sorted(glob.glob('staging_dir/toolchain-*/bin/aarch64-openwrt-linux-readelf'))
readelf_bin = rds[0] if rds else 'readelf'
re_out = subprocess.run([readelf_bin, '-d', bin_path], capture_output=True, text=True, check=True).stdout
needed = [l.strip() for l in re_out.splitlines() if 'NEEDED' in l]
needed_str = '\n'.join(needed)
has_mbedtls = ('libmbedcrypto' in needed_str or 'libmbedtls' in needed_str)
has_openssl = ('libssl.so' in needed_str or 'libcrypto.so' in needed_str)

report = (
    f'hostapd binary: {bin_path}\n'
    f'has ieee80211w (PMF 11w) config string: {has_pmf}\n'
    f'has sae_password (SAE) config string: {has_sae}\n'
    f'NEEDED libraries:\n{needed_str}\n'
    f'has mbedtls NEEDED libs: {has_mbedtls}, has openssl NEEDED libs: {has_openssl}\n'
)
print(report)
open(os.path.join(art, 'hostapd-config-check.txt'), 'w').write(report)
if not (has_pmf and has_sae and has_mbedtls and not has_openssl):
    raise SystemExit('FAIL: hostapd binary missing SAE/PMF or wrong TLS library linkage!')
print('Hostapd binary verification PASSED: SAE + PMF(11w) + mbedtls TLS confirmed in compiled binary!')
PYEOF

mkdir -p "$ART/prebuilt-apks"
FOUND_APKS=0
while IFS= read -r f; do
    cp "$f" "$ART/prebuilt-apks/"
    echo "Collected prebuilt package: $f"
    FOUND_APKS=$((FOUND_APKS + 1))
done < <(find bin/packages -type f -name '*.apk' 2>/dev/null | grep -E '/(ipq-wifi-cmcc_rax3000q|luci-theme-maofan|hostapd-basic-mbedtls|luci-base)-[^/]*\.apk$' || true)

[ "$FOUND_APKS" -ge 4 ] || { echo "Expected at least 4 prebuilt .apk files (BDF, maofan, luci-base, hostapd-basic-mbedtls), found $FOUND_APKS" >&2; false; }

echo "PREPARE_ONLY_ALL_CHECKS_PASSED" > "$ART/RESULT.txt"
date -u > "$ART/timestamp.txt"
echo "=== prepare-checks.sh completed: ALL PRE-FLIGHT CHECKS PASSED (no firmware image was built) ==="
