#!/usr/bin/env python3
"""Semantic verification of compiled ipq5018-rax3000q.dtb (decompiled via dtc -I dtb -O dts).

Parses dtc canonical DTS output with a quote-aware scanner, then checks every
property our 2.4G-only design relies on.
"""
import re
import sys


def strip_comments(text):
    return re.sub(r"/\*.*?\*/", "", text, flags=re.S)


class Node:
    def __init__(self, name):
        self.name = name
        self.props = {}
        self.children = []
        self.parent = None

    def walk(self):
        yield self
        for c in self.children:
            yield from c.walk()


def parse_dts(text):
    text = strip_comments(text)
    # Skip everything before '/ {' root
    root_pos = text.find("/ {")
    if root_pos < 0:
        raise ValueError("Could not find root '/ {' in decompiled DTS")
    text = text[root_pos:]

    root = None
    stack = []
    buf = []
    in_str = False
    esc = False

    def flush_prop():
        stmt = "".join(buf).strip()
        buf.clear()
        if not stmt or not stack:
            return
        if "=" in stmt:
            k, v = stmt.split("=", 1)
            stack[-1].props[k.strip()] = v.strip()
        else:
            stack[-1].props[stmt.strip()] = True  # boolean property like read-only;

    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_str:
            buf.append(ch)
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            buf.append(ch)
            i += 1
            continue

        if ch == "{":
            head = "".join(buf).strip()
            buf.clear()
            if root is None and head == "/":
                node = root = Node("/")
            else:
                if not stack:
                    raise ValueError(f"Unexpected '{{' outside root: {head!r}")
                m = re.match(r"^[A-Za-z_][A-Za-z0-9_]*:\s+(.+)$", head)
                clean_name = m.group(1).strip() if m else head
                node = Node(clean_name)
                node.parent = stack[-1]
                stack[-1].children.append(node)
            stack.append(node)
            i += 1
            continue

        if ch == ";":
            flush_prop()
            i += 1
            continue

        if ch == "}":
            flush_prop()
            if not stack:
                raise ValueError("Unmatched '}' in DTS")
            node = stack.pop()
            # expect optional ';' after closing brace; skip whitespace then consume ';' if present
            j = i + 1
            while j < n and text[j] in " \t\r\n":
                j += 1
            if j < n and text[j] == ";":
                i = j + 1
            else:
                i += 1
            continue

        buf.append(ch)
        i += 1

    if root is None:
        raise ValueError("No root node parsed")
    return root


def find_by_unit(root, unit_prefix):
    return [nd for nd in root.walk() if nd.name == unit_prefix or nd.name.startswith(unit_prefix + "@")]


def get_strings(val):
    if not isinstance(val, str):
        return []
    return re.findall(r'"((?:[^"\\]|\\.)*)"', val)


def get_cells(val):
    if not isinstance(val, str):
        return []
    out = []
    for grp in re.findall(r"<([^>]*)>", val):
        for tok in grp.split():
            tok = tok.strip()
            if tok.startswith("0x"):
                out.append(int(tok, 16))
            elif tok.isdigit():
                out.append(int(tok))
            else:
                raise ValueError(f"Unparseable DT cell token {tok!r} in {val!r}")
    return out


def main():
    if len(sys.argv) != 2:
        print("Usage: verify_dtb.py <decompiled.dts>", file=sys.stderr)
        sys.exit(2)
    text = open(sys.argv[1], encoding="utf-8").read()
    root = parse_dts(text)
    errs = []

    def check(cond, msg):
        status = "OK" if cond else "FAIL"
        print(f"[{status}] {msg}")
        if not cond:
            errs.append(msg)

    # 1. Board identity
    root_compat = get_strings(root.props.get("compatible", ""))
    check("cmcc,rax3000q" in root_compat, f"root compatible contains cmcc,rax3000q ({root_compat})")

    # 2. chosen bootargs
    chosen_nodes = [c for c in root.children if c.name == "chosen"]
    bootargs = get_strings(chosen_nodes[0].props.get("bootargs-append", ""))[0] if chosen_nodes else ""
    check("root=/dev/ubiblock0_1" in bootargs and "ubi.mtd=rootfs" in bootargs,
          f"bootargs-append has ubiblock0_1 and ubi.mtd=rootfs ({bootargs!r})")
    check("coherent_pool=2M" in bootargs, f"bootargs keeps coherent_pool=2M ({bootargs!r})")

    # 3. No 5G QCN6122 nodes anywhere
    all_units = [nd.name for nd in root.walk()]
    check(not any(x.startswith("wifi@b00a040") or x.startswith("wifi@b00b040") for x in all_units),
          "No QCN6122 wifi1/wifi2 (wifi@b00a040 / wifi@b00b040) nodes in DTB")
    check("qcn6122" not in text.lower(), "No 'qcn6122' strings anywhere in compiled DTB")

    # 4. 5G PCIe controller disabled
    pcie1 = find_by_unit(root, "pcie")
    p800 = [nd for nd in root.walk() if nd.name.startswith("pcie@80000000")]
    check(len(p800) == 1 and p800[0].props.get("status") == '"disabled"',
          f"pcie1 (pcie@80000000) status is disabled ({p800[0].props.get('status') if p800 else 'missing'})")

    # 5. 2.4G wifi node
    wifs = [nd for nd in root.walk() if nd.name.startswith("wifi@c000000")]
    check(len(wifs) == 1, "Exactly one wifi@c000000 node found")
    if wifs:
        w = wifs[0]
        check(w.props.get("status") == '"okay"', f"wifi status okay ({w.props.get('status')})")
        check(w.props.get("qcom,calibration-variant") == '"CMCC-RAX3000Q"',
              f"qcom,calibration-variant = {w.props.get('qcom,calibration-variant')}")
        mem_mode = get_cells(w.props.get("qcom,ath11k-fw-memory-mode", ""))
        check(mem_mode == [2], f"qcom,ath11k-fw-memory-mode == 2 ({mem_mode})")
        freq = get_cells(w.props.get("ieee80211-freq-limit", ""))
        check(freq == [2400000, 2483000], f"ieee80211-freq-limit = [2400000, 2483000] ({freq})")
        nvmem_names = get_strings(w.props.get("nvmem-cell-names", ""))
        check("calibration" in nvmem_names, f"nvmem-cell-names includes 'calibration' ({nvmem_names})")
        check("qcom,bdf-addr" not in w.props, "No legacy multi-PD qcom,bdf-addr property on wifi")
        check("mac-address" not in nvmem_names, "No nvmem mac-address cell on wifi (MAC handled via UCI, never patching caldata)")

    # 6. Q6 rproc & single-PD firmware / 27MiB memory region
    q6 = [nd for nd in root.walk() if nd.name.startswith("remoteproc@cd00000")]
    check(len(q6) == 1 and q6[0].props.get("status") == '"okay"', "q6v5_wcss remoteproc status okay")
    if q6:
        fw = get_strings(q6[0].props.get("firmware-name", ""))
        check(fw == ["ath11k/IPQ5018/hw1.0/q6_fw.mdt", "ath11k/IPQ5018/hw1.0/m3_fw.mdt"],
              f"q6v5_wcss firmware-name pair matches single-PD ({fw})")
        mr = get_cells(q6[0].props.get("memory-region", ""))
        check(len(mr) == 1, f"q6v5_wcss memory-region is a single phandle ({mr})")
        # memory-region phandle must equal q6_region's phandle (or check q6_region size directly)
    qr = [nd for nd in root.walk() if nd.name.startswith("wcss@4b000000")]
    check(len(qr) == 1, "q6_region (wcss@4b000000) found")
    if qr:
        r = get_cells(qr[0].props.get("reg", ""))
        check(len(r) == 4 and r[3] == 0x1B00000,
              f"q6_region size is single-PD 27 MiB (0x1b00000), not 48 MiB ({[hex(x) for x in r]})")

    # 7. TZ region expanded to 4 MiB (ends at 0x4b000000, no overlap with q6_region)
    tz = [nd for nd in root.walk() if nd.name.startswith("tz@4ac00000")]
    check(len(tz) == 1, "tz_region (tz@4ac00000) found")
    if tz:
        r = get_cells(tz[0].props.get("reg", ""))
        check(len(r) == 4 and r[0] == 0 and r[1] == 0x4AC00000 and r[2] == 0 and r[3] == 0x400000,
              f"tz_region reg = 0x4ac00000 size 0x400000 (4 MiB), ends at q6_region start ({[hex(x) for x in r]})")

    # 8. NAND ECC step/strength
    nand = [nd for nd in root.walk() if nd.name.startswith("nand@0")]
    check(len(nand) == 1, "SPI-NAND nand@0 node found")
    if nand:
        nd = nand[0]
        step = get_cells(nd.props.get("nand-ecc-step-size", ""))
        strength = get_cells(nd.props.get("nand-ecc-strength", ""))
        check(step == [512], f"nand-ecc-step-size = 512 ({step})")
        check(strength == [4], f"nand-ecc-strength = 4 ({strength})")

        # ART partition: label "0:art", read-only, nvmem calibration cell, no bogus MAC cells
        part_labels = [c for c in nd.walk() if c.props.get("label") == '"0:art"']
        check(len(part_labels) == 1, "partition with label '0:art' found under nand@0")
        if part_labels:
            p = part_labels[0]
            check("read-only" in p.props, "ART partition is read-only")
            lay = [c for c in p.children if c.name == "nvmem-layout"]
            check(len(lay) == 1, "ART partition has nvmem-layout")
            if lay:
                cal_nodes = [c for c in lay[0].children if c.props.get("reg") and get_cells(c.props["reg"]) == [0x1000, 0x20000]]
                check(len(cal_nodes) == 1, "ART nvmem calibration cell reg = <0x1000 0x20000> exists")
                check(not any("mac-address" in c.name or c.props.get("compatible") == '"mac-base"' for c in lay[0].children),
                      "ART nvmem-layout has no mac-base (0xFF) MAC cells")

    # 9. WAN/LAN DSA labels & no bogus MAC nvmem on wan port
    wan_ports = [c for c in root.walk() if c.props.get("label") == '"wan"']
    check(len(wan_ports) == 1, "DSA ethernet-port with label 'wan' exists")
    if wan_ports:
        check("nvmem-cell-names" not in wan_ports[0].props, "wan DSA port has no nvmem mac-address property")

    if errs:
        print(f"\nDTB VERIFICATION FAILED ({len(errs)} issues).", file=sys.stderr)
        sys.exit(1)
    print("\nDTB SEMANTIC VERIFICATION PASSED (2.4G-only, ECC4/512, 27MiB Q6, raw ART calibration, TZ 4MiB).")


if __name__ == "__main__":
    main()
