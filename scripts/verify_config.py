#!/usr/bin/env python3
"""Validate OpenWrt .config after `make defconfig` for RAX3000QY 2.4G-only profile.

Fails loudly if required packages/symbols were silently dropped by defconfig,
or if forbidden packages (5G Wi-Fi, PCIe ath11k, wpad/supplicant, USB, ext4,
Lua LuCI, proxy/adguard/mesh/watchcat plugins, etc.) got enabled.
"""
import os
import re
import sys


def parse_config(path):
    cfg = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            m = re.match(r"^#\s+(CONFIG_\S+)\s+is\s+not\s+set$", line)
            if m:
                cfg[m.group(1)] = "n"
                continue
            if line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            cfg[k.strip()] = v.strip()
    return cfg


REQUIRED_Y = [
    # Target & device profile
    "CONFIG_TARGET_qualcommax",
    "CONFIG_TARGET_qualcommax_ipq50xx",
    "CONFIG_TARGET_qualcommax_ipq50xx_DEVICE_cmcc_rax3000q",
    # 2.4G Wi-Fi stack + thermal + BDF
    "CONFIG_PACKAGE_kmod-ath11k-ahb",
    "CONFIG_PACKAGE_kmod-ath11k",
    "CONFIG_PACKAGE_kmod-mac80211",
    "CONFIG_PACKAGE_ath11k-firmware-ipq5018",
    "CONFIG_PACKAGE_ipq-wifi-cmcc_rax3000q",
    "CONFIG_ATH11K_THERMAL",
    "CONFIG_PACKAGE_kmod-thermal",
    "CONFIG_PACKAGE_kmod-hwmon-core",
    # Hostapd-only WPA2/WPA3 + PMF
    "CONFIG_PACKAGE_hostapd-basic-mbedtls",
    "CONFIG_PACKAGE_hostapd-common",
    # PPPoE / IPv6 / firewall / software flow offload
    "CONFIG_PACKAGE_ppp",
    "CONFIG_PACKAGE_ppp-mod-pppoe",
    "CONFIG_PACKAGE_odhcp6c",
    "CONFIG_PACKAGE_odhcpd-ipv6only",
    "CONFIG_PACKAGE_dnsmasq",
    "CONFIG_PACKAGE_firewall4",
    "CONFIG_PACKAGE_nftables",
    "CONFIG_PACKAGE_kmod-nft-offload",
    "CONFIG_PACKAGE_dropbear",
    # zram swap
    "CONFIG_KERNEL_SWAP",
    "CONFIG_PACKAGE_zram-swap",
    "CONFIG_PACKAGE_kmod-zram",
    # LuCI core, views, package manager, web server
    "CONFIG_PACKAGE_luci-base",
    "CONFIG_PACKAGE_luci-mod-status",
    "CONFIG_PACKAGE_luci-mod-system",
    "CONFIG_PACKAGE_luci-mod-network",
    "CONFIG_PACKAGE_luci-app-firewall",
    "CONFIG_PACKAGE_luci-proto-ppp",
    "CONFIG_PACKAGE_luci-proto-ipv6",
    "CONFIG_PACKAGE_luci-app-package-manager",
    "CONFIG_PACKAGE_uhttpd",
    "CONFIG_PACKAGE_uhttpd-mod-ubus",
    # Themes (maofan default via uci-defaults, bootstrap fallback)
    "CONFIG_PACKAGE_luci-theme-maofan",
    "CONFIG_PACKAGE_luci-theme-bootstrap",
    # Simplified Chinese translations
    "CONFIG_LUCI_LANG_zh_Hans",
    "CONFIG_PACKAGE_luci-i18n-base-zh-cn",
    "CONFIG_PACKAGE_luci-i18n-firewall-zh-cn",
    "CONFIG_PACKAGE_luci-i18n-package-manager-zh-cn",
]

# Exact package names forbidden (CONFIG_PACKAGE_<name> must not be y or m)
FORBIDDEN_PKGS = {
    "wpad", "wpad-basic", "wpad-basic-mbedtls", "wpad-basic-openssl", "wpad-basic-wolfssl",
    "wpad-mbedtls", "wpad-openssl", "wpad-wolfssl", "wpad-mini",
    "wpad-full-internal", "wpad-full-openssl", "wpad-full-wolfssl", "wpad-full-mbedtls",
    "wpad-mesh", "wpad-mesh-mbedtls", "wpad-mesh-openssl", "wpad-mesh-wolfssl",
    "wpa-supplicant", "wpa-supplicant-basic", "wpa-supplicant-mini", "wpa-supplicant-mbedtls",
    "wpa-supplicant-openssl", "wpa-supplicant-wolfssl", "wpa-supplicant-p2p-internal",
    "wpa-supplicant-mesh", "wpa-supplicant-mesh-mbedtls", "wpa-supplicant-mesh-openssl",
    "hostapd", "hostapd-basic", "hostapd-mini", "hostapd-mbedtls", "hostapd-openssl",
    "hostapd-wolfssl", "hostapd-full-internal", "hostapd-full-openssl", "hostapd-full-wolfssl",
    "hostapd-full-mbedtls",
    # 5G / PCIe Wi-Fi & non-IPQ5018 firmware
    "kmod-ath11k-pci", "ath11k-firmware-ipq5018-qcn6122", "ath11k-firmware-qcn9074",
    "ath11k-firmware-qca2066", "ath11k-firmware-qca6390", "ath11k-firmware-wcn6750",
    "ath11k-firmware-wcn6855",
    # USB / filesystems / block
    "kmod-usb3", "kmod-usb-dwc3", "kmod-usb-dwc3-qcom", "kmod-usb2", "kmod-usb-core",
    "kmod-usb-xhci-hcd", "kmod-usb-xhci-mtk", "usbutils", "e2fsprogs", "kmod-fs-ext4",
    "losetup", "kmod-fs-jffs2", "kmod-fs-vfat", "kmod-fs-exfat", "block-mount",
    # DNS / adblock / proxy / mesh / plugins not requested
    "dnsmasq-full", "smartdns", "luci-app-smartdns", "adguardhome", "luci-app-adguardhome",
    "adbyby-plus", "luci-app-adbyby-plus", "passwall", "passwall2", "luci-app-passwall",
    "luci-app-passwall2", "openclash", "luci-app-openclash", "mihomo", "luci-app-mihomo",
    "clash", "sing-box", "luci-app-sing-box", "xray-core", "v2ray-core",
    "watchcat", "luci-app-watchcat", "autoreboot", "luci-app-autoreboot",
    "sqm-scripts", "luci-app-sqm", "miniupnpd", "luci-app-upnp", "upnpd",
    "nlbwmon", "luci-app-nlbwmon", "collectd", "luci-app-statistics",
    "ddns-scripts", "luci-app-ddns", "mesh11sd", "batmand", "batctl",
    # Maofan dashboard daemon suite (pure theme ONLY)
    "luci-app-maofan", "maofan-data", "maofan-stun", "maofan-screen", "luci-mod-dashboard",
    # LuCI unwanted / legacy / opkg-only package manager
    "luci-lua-runtime", "luci-app-opkg", "luci", "luci-light",
}

FORBIDDEN_PREFIXES = (
    "CONFIG_PACKAGE_kmod-ath10k",
    "CONFIG_PACKAGE_ath10k-firmware",
    "CONFIG_PACKAGE_kmod-mt76",
    "CONFIG_PACKAGE_kmod-rtl",
    "CONFIG_PACKAGE_kmod-brcm",
    "CONFIG_PACKAGE_kmod-usb-",
)


def main():
    if len(sys.argv) < 2:
        print("Usage: verify_config.py <.config> [out_dir]", file=sys.stderr)
        sys.exit(2)
    cfg_path = sys.argv[1]
    out_dir = sys.argv[2] if len(sys.argv) > 2 else None
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)

    cfg = parse_config(cfg_path)
    errors = []
    lines_out = []

    for key in REQUIRED_Y:
        val = cfg.get(key, "ABSENT")
        status = "OK" if val == "y" else "FAIL"
        lines_out.append(f"[{status}] {key} = {val} (expected y)")
        if val != "y":
            errors.append(f"Required symbol missing/not =y: {key} (got {val})")

    for pkg in sorted(FORBIDDEN_PKGS):
        key = f"CONFIG_PACKAGE_{pkg}"
        val = cfg.get(key, "n")
        if val in ("y", "m"):
            lines_out.append(f"[FAIL] forbidden {key} = {val}")
            errors.append(f"Forbidden package enabled: {key}={val}")

    for key, val in sorted(cfg.items()):
        if val not in ("y", "m"):
            continue
        for pref in FORBIDDEN_PREFIXES:
            if key.startswith(pref):
                errors.append(f"Forbidden package by prefix enabled: {key}={val}")

    # Any other wpad-* / wpa-supplicant-* packages not explicitly listed above
    for key, val in sorted(cfg.items()):
        if val not in ("y", "m") or not key.startswith("CONFIG_PACKAGE_"):
            continue
        name = key[len("CONFIG_PACKAGE_"):]
        if name.startswith("wpad") or name.startswith("wpa-supplicant"):
            if key not in ("CONFIG_PACKAGE_hostapd-common",):
                errors.append(f"Forbidden supplicant/wpad family package enabled: {key}={val}")
        if name.startswith("kmod-usb"):
            errors.append(f"Forbidden USB kmod package enabled: {key}={val}")
        if name.startswith("luci-i18n-") and not name.endswith("-zh-cn") and val == "y":
            errors.append(f"Unexpected non-zh-cn i18n package selected: {key}={val}")

    # Informational: package signing & ccache
    for info_key in ("CONFIG_SIGNED_PACKAGES", "CONFIG_USE_APK", "CONFIG_CCACHE",
                     "CONFIG_LUCI_JSMIN", "CONFIG_LUCI_UTMIN", "CONFIG_LUCI_CSSTIDY"):
        lines_out.append(f"[INFO] {info_key} = {cfg.get(info_key, 'ABSENT')}")

    # List all selected packages and all luci packages
    sel_pkgs = sorted(k[len("CONFIG_PACKAGE_"):] for k, v in cfg.items()
                      if k.startswith("CONFIG_PACKAGE_") and v == "y")
    luci_pkgs = sorted(k for k in sel_pkgs if k.startswith("luci"))
    lines_out.append(f"\nTotal selected CONFIG_PACKAGE_*=y count: {len(sel_pkgs)}")
    lines_out.append("Selected luci* packages (=y):")
    for p in luci_pkgs:
        lines_out.append(f"  {p}")
    lines_out.append("\nAll selected CONFIG_PACKAGE_*=y:")
    for p in sel_pkgs:
        lines_out.append(f"  {p}")

    report = "\n".join(lines_out) + "\n"
    print(report)
    if out_dir:
        with open(os.path.join(out_dir, "verify-report.txt"), "w", encoding="utf-8", newline="\n") as f:
            f.write(report)
        with open(os.path.join(out_dir, "packages-selected.txt"), "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(sel_pkgs) + "\n")
        with open(os.path.join(out_dir, "config.config"), "w", encoding="utf-8", newline="\n") as f:
            with open(cfg_path, encoding="utf-8", errors="replace") as src:
                f.write(src.read())

    if errors:
        print("\nVERIFY_CONFIG FAILED:", file=sys.stderr)
        for e in errors:
            print("  - " + e, file=sys.stderr)
        sys.exit(1)
    print("VERIFY_CONFIG PASSED: all required packages/symbols present, no forbidden packages enabled.")


if __name__ == "__main__":
    main()
