#!/usr/bin/env python3
"""Verify LuCI package view/template/ACL/translation sources exist in pinned feed.

Uses exact paths checked against luci commit 9e20a76d20622946096bccacbe4557ddcc2adcd2
and cross-checks every menu.d view/template reference of selected packages so we know
LuCI pages are complete without pulling luci-lua-runtime or dashboard plugins.
"""
import glob
import json
import os
import sys

EXPECTED_FILES = [
    # Core web & dispatcher
    "modules/luci-base/Makefile",
    "modules/luci-base/htdocs/cgi-bin/luci",
    "modules/luci-base/root/usr/share/rpcd/acl.d/luci-base.json",
    "modules/luci-base/po/zh_Hans/base.po",
    # Status (overview uses ucode template admin_status/index.ut)
    "modules/luci-mod-status/ucode/template/admin_status/index.ut",
    "modules/luci-mod-status/root/usr/share/rpcd/acl.d/luci-mod-status-index.json",
    "modules/luci-mod-status/htdocs/luci-static/resources/view/status/load.js",
    "modules/luci-mod-status/htdocs/luci-static/resources/view/status/wireless.js",
    "modules/luci-mod-status/htdocs/luci-static/resources/view/status/nftables.js",
    "modules/luci-mod-status/htdocs/luci-static/resources/view/status/syslog.js",
    "modules/luci-mod-status/htdocs/luci-static/resources/view/status/dmesg.js",
    # System (password, flash, startup, dropbear, leds)
    "modules/luci-mod-system/htdocs/luci-static/resources/view/system/password.js",
    "modules/luci-mod-system/htdocs/luci-static/resources/view/system/flash.js",
    "modules/luci-mod-system/htdocs/luci-static/resources/view/system/system.js",
    "modules/luci-mod-system/htdocs/luci-static/resources/view/system/dropbear.js",
    "modules/luci-mod-system/htdocs/luci-static/resources/view/system/leds.js",
    "modules/luci-mod-system/root/usr/share/rpcd/acl.d/luci-mod-system.json",
    # Network (interfaces, wireless, DHCP, DNS)
    "modules/luci-mod-network/htdocs/luci-static/resources/view/network/interfaces.js",
    "modules/luci-mod-network/htdocs/luci-static/resources/view/network/wireless.js",
    "modules/luci-mod-network/htdocs/luci-static/resources/view/network/dhcp.js",
    "modules/luci-mod-network/htdocs/luci-static/resources/view/network/dns.js",
    "modules/luci-mod-network/root/usr/share/rpcd/acl.d/luci-mod-network.json",
    # Firewall app
    "applications/luci-app-firewall/htdocs/luci-static/resources/view/firewall/zones.js",
    "applications/luci-app-firewall/htdocs/luci-static/resources/view/firewall/rules.js",
    "applications/luci-app-firewall/htdocs/luci-static/resources/view/firewall/forwards.js",
    "applications/luci-app-firewall/po/zh_Hans/firewall.po",
    # Package manager (apk)
    "applications/luci-app-package-manager/htdocs/luci-static/resources/view/package-manager.js",
    "applications/luci-app-package-manager/root/usr/share/luci/menu.d/luci-app-package-manager.json",
    "applications/luci-app-package-manager/po/zh_Hans/package-manager.po",
    # Protocols
    "protocols/luci-proto-ppp/htdocs/luci-static/resources/protocol/pppoe.js",
    "protocols/luci-proto-ipv6/htdocs/luci-static/resources/protocol/dhcpv6.js",
    # Bootstrap theme (fallback)
    "themes/luci-theme-bootstrap/Makefile",
]


def main():
    ow_dir = sys.argv[1] if len(sys.argv) > 1 else os.getcwd()
    luci = os.path.join(ow_dir, "feeds", "luci")
    errors = []

    for rel in EXPECTED_FILES:
        p = os.path.join(luci, rel)
        ok = os.path.isfile(p)
        print(f"[{'OK' if ok else 'FAIL'}] {rel}")
        if not ok:
            errors.append(f"Missing LuCI source file: {rel}")

    # Parse all menu.d JSON files belonging to our selected LuCI packages and verify
    # referenced view JS / template files exist within the corresponding package.
    selected_mods = [
        ("modules/luci-mod-status", "modules/luci-mod-status/htdocs/luci-static/resources", "modules/luci-mod-status/ucode/template"),
        ("modules/luci-mod-system", "modules/luci-mod-system/htdocs/luci-static/resources", "modules/luci-mod-system/ucode/template"),
        ("modules/luci-mod-network", "modules/luci-mod-network/htdocs/luci-static/resources", "modules/luci-mod-network/ucode/template"),
        ("applications/luci-app-firewall", "applications/luci-app-firewall/htdocs/luci-static/resources", "applications/luci-app-firewall/ucode/template"),
        ("applications/luci-app-package-manager", "applications/luci-app-package-manager/htdocs/luci-static/resources", "applications/luci-app-package-manager/ucode/template"),
    ]

    checked_views = 0
    for mod_rel, res_rel, tpl_rel in selected_mods:
        for mj in glob.glob(os.path.join(luci, mod_rel, "root/usr/share/luci/menu.d/*.json")):
            data = json.load(open(mj, encoding="utf-8"))
            for route, ent in data.items():
                action = ent.get("action") or {}
                if action.get("type") == "view":
                    vp = os.path.join(luci, res_rel, "view", action["path"] + ".js")
                    checked_views += 1
                    if not os.path.isfile(vp):
                        # Routes with fs/uci guards may reference optional addon views inside other packages;
                        # report them separately, only fail for core pages without guards.
                        deps = ent.get("depends") or {}
                        has_fs_or_uci_guard = ("fs" in deps) or ("uci" in deps)
                        print(f"[{'WARN-optional' if has_fs_or_uci_guard else 'FAIL'}] menu view {route} -> {action['path']}.js")
                        if not has_fs_or_uci_guard:
                            errors.append(f"Core menu view missing: {route} -> {vp}")
                    else:
                        print(f"[OK] menu view {route} -> view/{action['path']}.js")
                elif action.get("type") == "template":
                    tp = os.path.join(luci, tpl_rel, action["path"] + ".ut")
                    if not os.path.isfile(tp):
                        # some templates may live in luci-base template dir
                        alt = os.path.join(luci, "modules/luci-base/ucode/template", action["path"] + ".ut")
                        if not os.path.isfile(alt):
                            errors.append(f"Menu template missing: {route} -> {action['path']}.ut")
                            print(f"[FAIL] template {route} -> {action['path']}.ut")
                        else:
                            print(f"[OK] template {route} -> luci-base {action['path']}.ut")
                    else:
                        print(f"[OK] template {route} -> {action['path']}.ut")

    print(f"\nChecked {len(EXPECTED_FILES)} explicit LuCI files and {checked_views} menu view entries.")
    if errors:
        print("LUCI SOURCE VERIFICATION FAILED:", file=sys.stderr)
        for e in errors:
            print("  - " + e, file=sys.stderr)
        sys.exit(1)
    print("LUCI SOURCE VERIFICATION PASSED (pure ucode/JS views, templates, ACLs, zh_Hans po).")


if __name__ == "__main__":
    main()
