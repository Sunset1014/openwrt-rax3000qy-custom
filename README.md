# CMCC RAX3000Q / QY 定制 OpenWrt（2.4G-only · 低内存高余量 · 控温不降满血性能）

> **导航 / Navigation**: **[简体中文](#简体中文文档) | [English](#english-documentation)**

适用于二手中国移动 **CMCC RAX3000Q / RAX3000QY**（高通 IPQ5018、256 MiB 内存、Dosilicon DS35M1GA SPI-NAND）的**纯官方 OpenWrt 路线**定制固件。目标不是堆插件，而是做一台长期稳定跑着、轻量干净、2.4G 信号满血的路由器。

- **固件 Release（首刷与升级镜像）**：[Releases · `build-r15-a1`](https://github.com/Sunset1014/openwrt-rax3000qy-custom/releases/tag/build-r15-a1)
- **可选 NAT1 免重刷签名扩展包（不需重刷固件）**：[Releases · `nat1-addon-r15-a1`](https://github.com/Sunset1014/openwrt-rax3000qy-custom/releases/tag/nat1-addon-r15-a1)
- **在线签名 kmod 源（备用扩展仓库）**：`https://sunset1014.github.io/openwrt-rax3000qy-custom/kmods/packages.adb`

---

## 目录（中文）

1. [设计优先级与基线](#1-设计优先级与基线)
2. [硬件事实与适配要点](#2-硬件事实与适配要点)
3. [核心定制与踩坑经验（宝贵实战记录）](#3-核心定制与踩坑经验)
4. [镜像文件说明与刷机红线](#4-镜像文件说明与刷机红线)
5. [首刷后配置与安全默认](#5-首刷后配置与安全默认)
6. [日常使用、扩展与维护指南](#6-日常使用扩展与维护指南)
7. [实机压测与性能验证结论](#7-实机压测与性能验证结论)
8. [已知无害日志提示速查](#8-已知无害日志提示速查)
9. [仓库结构与自动化构建](#9-仓库结构与自动化构建)
10. [隐私与安全边界](#10-隐私与安全边界)

---

## 1. 设计优先级与基线

### 1.1 四大优先级（严格按顺序取舍）

1. **2.4G 无线信号高速稳定（彻底不要 5G）**
2. **内存占用低、余量大**
3. **控温不降满血性能（CPU 永不降频，高温时才限制射频占空比）**
4. **功能极简、无后台花活**

### 1.2 软件基线（全部锁死精确 commit）

- **源码**：纯官方 `openwrt/openwrt` `main`，锁定 commit `dc90bac4ce4525d56c87a16a49ea81c9a59a40aa`（浅克隆构建时 LuCI 版本串显示为 `r0-dc90bac`，内核 `Linux 6.18.71`）。
- **Feed 仅两个**（不引第三方大 feed）：
  - `packages`: `239931a05db436c129b508d421ab9aa385953b01`
  - `luci`: `9e20a76d20622946096bccacbe4557ddcc2adcd2`
- **网络栈**：**不采用 NSS/ECM 驱动栈**，走纯上游 `stmmac`（`DWMAC_IPQ5018`）+ `qca8k` DSA 交换 + 官方 `ath11k`（`kmod-ath11k-ahb`）。开启**软件流卸载** `flow_offloading='1'`，关闭硬流卸载 `flow_offloading_hw='0'`。
- **CPU 频率**：官方补丁 `0912` 移除会导致卡顿的 800 MHz OPP；CPU 额定 **1008 MHz 固定满血**（`scaling_min_freq = scaling_max_freq = 1008000`），不超频、不降频。

---

## 2. 硬件事实与适配要点

- **SoC**：IPQ5018（2× Cortex-A53 @ 1008 MHz），256 MiB RAM。
- **交换**：外置 QCA8337 交换芯片（新固件 DSA 端口 `wan` + `lan1` / `lan2` / `lan3`，三口桥接互通，`wan` 独立）。
  - 旧 ImmortalWrt 使用 `eth0`/`eth1` swconfig 配置，**不可直接拷贝到本固件**（接口名完全不同）。
- **闪存**：Dosilicon **DS35M1GA**（128 MiB SPI-NAND），厂商 ID `0xE5`、readid `0x21`、ECC4/512（64B OOB），出厂实测 0 坏块。内核合入补丁 `0960` 支持该颗粒，DTS 固定 `nand-ecc-step-size = <512>`、`nand-ecc-strength = <4>`。
  - 内核 `qcomsmempart` 会把 MTD 标签转小写：ART 分区在 OpenWrt 下是 **`0:art`**（旧固件显示 `0:ART`），大小 `1 MiB`（`mtd13`），`rootfs`（`mtd15`）大小 `110 MiB`。
- **ART 出厂数据特性**：ART `0x0–0xFFF` 全为 `FF`（**没有出厂 MAC**），SoC 序列号为 `"0"` 不可用；2.4G 射频校准数据在 **`0:art` 偏移 `0x1000`、长度 `128 KiB`（`0x20000`）**。
- **MTD 分区铁律**：U-Boot（`0:appsbl` / `mtd11`）、MIBIB、`BOOTCONFIG`、环境变量（`mtd10` `0:appsblenv`）与 **ART（`mtd13`）** 全程保持原样不动。

---

## 3. 核心定制与踩坑经验

### 3.1 2.4G-only DTS、Q6 固件内存与校准数据

- **彻底去除 5G**：不引入 `ipq5018-qcn6122.dtsi`（无 `wifi1`/`wifi2` QCN6122 节点），`pcie1` 显式 `disabled`，不设 `qcom,bdf-addr`。
- **内存布局（q6 与可信区）**：
  - `q6_region` 采用单 PD **27 MiB**；
  - `tz_region` 扩为 **4 MiB**（结束地址 `0x4b000000`，刚好不碰 Q6 区）；
  - 启动参数追加 `swiotlb=1 coherent_pool=2M`（配合 `swiotlb=1` 减少 DMA 预留内存占用）。
  - `q6v5_wcss` 使用单 PD 固件对 `q6_fw.mdt` + `m3_fw.mdt`（来自 `ath11k-firmware-ipq5018`），`&wifi` `status = "okay"`、`qcom,rproc = <&q6v5_wcss>`、`fw-memory-mode = <2>`、`ieee80211-freq-limit = <2400000 2483000>`、校准变体 `CMCC-RAX3000Q`。
- **校准数据路径（不改 MAC、不碰射频参数表）**：
  - 主路径通过 DTS nvmem `calibration` 单元直接读取 `0:art` `0x1000` 原始 128 KiB 校准数据，内核原样下发。
  - `11-ath11k-caldata` 兜底只做 `caldata_extract "0:art" 0x1000 0x20000`，**绝不调用 `ath11k_patch_mac`**。
  - **教训**：强行用 `ath11k_patch_mac` 改校准区 MAC 会破坏 RF 参数表布局，导致 Q6 `phyrf_reset.c` 断言失败或 WMI ready 超时 `-110`。
- **内存节省结果**：2.4G-only 后内核可见可用 `MemTotal` 约 **198 MiB**（`202956 kB`），应用层进程匿名内存仅数 MB。

### 3.2 BDF（`board-2.bin`）交付与 `apk` 文件归属冲突

- 本仓库 `package/ipq-wifi-cmcc_rax3000q` 打包定制 BDF `board-2.bin`（完整容器文件 655,724 字节，SHA-256 `1452c687c698e7af6f5499839446132aa9ee2d9d858440e9b274bf63c06611ee`；其中标准 2.4G BDF payload 为 131,072 字节）。
- **踩坑**：若用普通 `INSTALL_DATA` 直接往 `/lib/firmware/ath11k/IPQ5018/hw1.0/board-2.bin` 安装，会和 `ath11k-firmware-ipq5018` 争夺同一文件所有权，触发 `apk` 文件归属冲突报错。
- **解法**：采用官方 `ipq-wifi` 同款 **`install-overlay`** 机制——文件先放进包内 `/rootfs-overlay/...` 路径，待所有 `.apk` 包解压完成后由 `default_postinst` 覆盖到目标 rootfs 并自动清理 `/rootfs-overlay`。`scripts/verify-rootfs.sh` 严格验证 rootfs 内 BDF SHA 一致且无 `/rootfs-overlay` 残留。

### 3.3 无线驱动、认证与安全

- `hostapd-basic-mbedtls`（无 `wpa_supplicant`、无 `wpad` 守护进程）。
- 已实证 `CONFIG_SAE=y`、mbedtls TLS 与 PMF（`ieee80211w`）编译内建，原生支持：
  - 加密：`sae-mixed`（LuCI 下拉框显示英文 `WPA2-PSK/WPA3-SAE Mixed Mode`）
  - 管理帧保护：`ieee80211w = '1'`（**可选**，对应 LuCI 选项「可选」，不要选「强制」以免老 IoT 设备连不上）
  - 国家码 `CN`、带宽 `HE20`（20 MHz，2.4G 抗干扰首选）、默认 SSID `762_2.4G`、信道默认 `1`（实测后可固定为更干净的 1/6/11 之一）。
- 关闭 `MAC80211_MESH` 与 `DEBUGFS`；LuCI 纯 ucode/JS，**无 Lua 运行时**（不装 `luci-lua-runtime`）。
- LuCI 简体中文包：`luci-i18n-base-zh-cn`、`luci-i18n-firewall-zh-cn`、`luci-i18n-package-manager-zh-cn`。
- 默认主题 **maofan 1.3.6**（vendor 到仓库 `package/luci-theme-maofan`，修改仅去多余跳转/按钮并使用本地壁纸，不联网拉取资源），保留 `luci-theme-bootstrap` 作为后备。

### 3.4 内存与温控策略（方案 A：`thermal-guard`）

- **内存兜底**：`zram-swap`（默认 lzo 压缩，容量约为 `MemTotal/2` 即约 99 MiB，按需分配物理内存）+ sysctl `vm.percpu_pagelist_high_fraction=100`（减少 per-cpu 空闲页滞留，保留官方 `min_free_kbytes` 安全水位）。
- **温控原则**：`thermal-guard`（`ash` + `procd` 守护，脚本 `/usr/sbin/thermal-guard.sh`，配置 `/etc/config/thermal_guard`）平时绝不干预射频：

  | 项目 | 数值 |
  |---|---|
  | 轮询间隔 / 回差 | 30 秒 / 5°C 回差恢复 |
  | 平时状态 | `ath11k_thermal` `cur_state = 0`（发射占空比关闭 0%，满血），CPU 恒定 1008 MHz |
  | SoC 温度阈值（多 zone 最大值） | ≥ 92°C → 15% OFF；≥ 96°C → 35% OFF；≥ 100°C → 60% OFF |
  | Wi-Fi 射频温度（`ath11k_hwmon`） | ≥ 88°C → 15% OFF；≥ 93°C → 35% OFF；≥ 97°C → 60% OFF |
  | 停止服务 | 自动复位 `cur_state = 0` |

- **夏季高温估算**：温升遵循「环境温度 + 固定温升 ΔT」近似规律。冬季实测满载温升 ΔT 约 36–38°C（室内约 18°C 时满载峰值 56°C），外推至夏季 37°C 环境温度，满载芯片温度约 75–80°C，仍低于 88°C 第一档阈值；物理摆放上避免塞进密闭弱电箱或与光猫叠放可进一步压低温度。

### 3.5 稳定本地单播 MAC 派生（解决出厂无 MAC）

ART 无出厂 MAC、SoC 序列号全为 `"0"`，若用芯片默认 `00:11:22:...` 容易在同型号设备间撞 MAC。首启脚本 `99-rax3000q-defaults`（运行一次后自删）：

- 读取 `0:art` 偏移 `0x1000` 的 128 KiB 校准区计算哈希，派生稳定唯一的 `02:` 本地管理单播 MAC；
- 分配规则：LAN `base`、WAN `base+1`、2.4G Wi-Fi `base+2`；
- 写入标准 UCI 项（`network.lan.macaddr`、`network.wan.macaddr`、`wireless.default_radio0.macaddr` 等），重启 MAC 不漂移，也无需改动 ART 校准数据。
- 注：DTS/上游接口默认属性下，`br-lan` 桥 MAC 与 `lanX` DSA 从接口 MAC 在运行时可显示为交换驱动默认值（不影响通信与 IPv6 网关），WAN、`eth0` 与 Wi-Fi 均为派生 MAC。刻意不为桥 MAC 做运行时强改以免引起 IPv6 RA 链路本地网关地址波动。

### 3.6 网络、PPPoE 与 IPv6 配置踩坑

- LAN `192.168.1.1/24`（`ip6assign='60'`），桥端口 `lan1 lan2 lan3`，WAN 设备独立为 `wan`。
- PPPoE：`ppp` + `ppp-mod-pppoe`，MTU/MRU 1492，防火墙 `mtu_fix='1'`（MSS 自动钳制防分片问题）。
- **重拨间隔保护（`holdoff`）**：运营商（电信 BRAS/RADIUS）在 PPPoE 意外断开后若立刻密集重拨，会返回 `RADIUS-0036: Duplicate dialing time is too short` 连拒数次。设置 `uci set network.wan.holdoff='15'`（只写配置、下次拨号生效）给运营商旧会话留 15 秒释放时间。
- **IPv6 踩坑（重点）**：
  - 在 OpenWrt 新版 `netifd` 中，PPPoE 接口 `wan` 默认走 IPv6CP 并在隧道 `pppoe-wan` 上自动派生一个 `dynamic` 的子接口 **`wan_6`**（`proto: dhcpv6`、`l3_device: pppoe-wan`），由它向运营商申请 IPv6 PD 前缀。
  - **不要保留默认的独立 `network.wan6`（`device='wan'`, `proto='dhcpv6'`）**：它会去裸物理口 `wan` 上跑 `odhcp6c`，永远处于 `up=false, pending=true` 空转，多跑一个无意义的 `odhcp6c` 进程。直接 `uci delete network.wan6 && uci commit network && ifdown wan6` 清理即可（PPPoE 派生的 `wan_6` 不受影响）。
  - LAN 默认 RA/DHCPv6 server 开启（SLAAC `ra_slaac='1'`）。当运营商重拨换了新 PD 前缀时，`odhcpd` 会按 **RFC 9096** 把旧前缀设为 `deprecated`（`preferred_lft 0`）并在十几分钟后自动过期清理——日志里出现 `No default route present, setting ra_lifetime to 0` 与 `rfc9096` 提示属标准撤回旧前缀流程。
- **防火墙**：默认 `input='REJECT'`、`forward='REJECT'`，WAN 区 `input='REJECT'`、`forward='DROP'`、`masq='1'`，出厂**没有任何端口转发（`redirect` 数量为 0）**。`dnsmasq` 开启 `rebind_protection` 防 DNS 重绑定攻击。

### 3.7 2.4G 信道选择实战经验（不要盲信理论信道数）

- 2.4G 坚持 **1 / 6 / 11** 非重叠正交信道与 `HE20`（20 MHz）——不要开 40 MHz 带宽，不要选与邻频重叠的非标准信道。
- **实测比信号推算更准**：AP 信标信号强弱不等于真实 CCA 繁忙度。通过**同一客户端、同一时段、同一方法**（如 `iperf3 --bidir` 双向同时打流）对比 1/6/11 的真实吞吐选择信道。
  - 参考一次真实密集住宅区实测：信道 1 同频 25 个邻居 AP、最强邻居 -37 dBm、射频频繁忙率约 63.9%；同场对比信道 6 双向合计约 181.5 Mbps、信道 1 约 108.3 Mbps、信道 11 约 79.3 Mbps（信道 11 虽同频 0 邻居，但被两侧邻频强信号夹击，上行反而最差）。最终固定信道 6 并把 `ieee80211w` 设为 `'1'`。
- **两个测试陷阱**：
  1. Windows 客户端防火墙在公用网络下**默认拦截入站 ICMP ping**，用路由器 `ping 客户端IP` 判断信道好坏会全丢包误判，应看 `iperf3` 真实吞吐与 `iw dev ... survey dump` 增量。
  2. Windows AX200 网卡在电源节能模式下会切换 SMPS（空间复用省电，`STA-OPMODE-SMPS-MODE-CHANGED` 日志），空闲时瞬时位率会在 149.3 / 286.7 Mbps 间切换，大流量跑起来后恢复满速，属正常网卡行为。
- 无线电环境随邻居作息时间变化（晚高峰更拥挤）；本固件固定在最优实测信道比开 `channel='auto'` 更稳定可控。

### 3.8 签名 APK 包、kmod 源与网络可达性踩坑

- 固件开启 `CONFIG_SIGNED_PACKAGES=y`，内置专属公钥 `/etc/apk/keys/public-key.pem`；签名私钥保存在 GitHub Actions Cache（键 `openwrt-rax3000qy-apk-keypair-v1`），绝不进入 git 仓库。
- 发布脚本 `scripts/publish-pages.sh` 与独立工作流 `.github/workflows/publish-kmods.yml` 在发布前强制执行**三道门禁**：
  1. 构建用 `.config` 与指定 Release 的 `config.buildinfo` 逐字节一致；
  2. `kernel.version` 与 Release manifest 中的 `kernel` 版本（含 `.vermagic` 哈希）完全一致；
  3. 私钥派生公钥与 `public-key.pem`、以及固件 rootfs `/etc/apk/keys/` 中公钥的 DER 指纹一致。
- **踩坑 1（国内 IPv6 到 GitHub Pages 被重置）**：`sunset1014.github.io` 的 DNS 同时返回 IPv6（`2606:50c0::/32`）。实测部分运营商 IPv6 国际链路访问 GitHub Pages 会卡死并被重置（`Connection reset prematurely`），导致路由器 `apk`（优先走 IPv6）报 `TLS: server certificate not trusted` 或 `I/O error`；而强制 IPv4 访问完全正常。
  - **解法**：在路由器 `/etc/hosts` 加一行 GitHub Pages 官方 IPv4（例如 `185.199.108.153 sunset1014.github.io`），URL 仍写域名 HTTPS（TLS SNI 与证书域名校验照常生效），`musl getaddrinfo` 只返回 IPv4，`apk` 和 LuCI 软件包页立即恢复正常。全程无需 `--allow-untrusted`。
- **踩坑 2（apk 3.0 本地目录源与升级包写法）**：
  - OpenWrt 现在的包管理器是 `apk-tools 3.0`（ADB 索引格式）。若 `--repository` 只给一个本地目录路径（如 `/tmp/pkgs`），它会去找旧格式的 `APKINDEX.tar.gz` 而忽略 `packages.adb`。
  - **正确写法**：`--repository` 必须指向具体的 `packages.adb` 文件（例如 `--repository /tmp/pkgs/packages.adb`），这样既可离线读取又会严格验证索引签名（不加 `--allow-untrusted`）。
  - 若某个包已安装（例如 `r1`）而你想把本地索引里带补丁的 `r101` 装上，**必须显式写 `包名=版本`**（如 `'nftables-json=1.1.7-r101'`）或用 `--upgrade`——只写包名 `nftables-json` 会被 `apk` 认为已满足而跳过升级。
- 换固件后 Windows 客户端 `ssh` 若报 `REMOTE HOST IDENTIFICATION HAS CHANGED`，先运行 `ssh-keygen -R 192.168.1.1` 再连接。

### 3.9 免重刷加装 NAT1（Full Cone NAT）与网页开关经验

- **为什么不能直接装现成 kmod**：官方 `packages` 源没有 Fullcone 内核模块；第三方源编译的 `kmod-*` 与自编译固件的内核 `.vermagic` 哈希（`kernel (~hash)`）不同，`apk` 拒绝安装，强装会因内核格式不匹配失败。老牌 `nft-fullcone` 独立仓库已归档且不支持新内核；部分内核补丁式 Fullcone 改 `nf_conntrack` 结构体、需替换运行中的核心模块，等同于重刷内核。
- **可行免重刷方案（本仓库已实践并验证）**：
  - 在与固件完全相同的源码 commit、feeds 和 `.config` 下，单独交叉编译**独立内核模块** `nft_fullcone.ko`（源 `fullcone-nat-nftables/nft-fullcone` commit `07d93b6` + 社区新内核适配补丁），用固件同一私钥签名生成 `packages.adb` 索引；同时把同版本 `libnftnl`（`1.3.2`）和 `nftables`（`1.1.7`）打上 `fullcone` 语法补丁并以更高 release 号（`r101`）编译——**三个包均为 `.apk`，直接在当前系统安装，不重刷固件**。
  - 内核 `.config` 未开启 `CONFIG_NF_CONNTRACK_EVENTS` 时，需给模块源码加 `#ifdef CONFIG_NF_CONNTRACK_EVENTS` 条件编译保护补丁，去掉 `Makefile` 中强制 `KCONFIG` 事件检查与 `-Werror`，编译传 `KCFLAGS=-Wno-error`。
  - **开关设计不改 `firewall4` 任何文件**：Full Cone 必须**双向配合**——出站方向把 `srcnat_wan` 的 `masquerade` 原子替换为 `fullcone`（`nft replace rule`），入站方向同时在 `prerouting` 主链 `dstnat` 插入 `iifname { "wan", "pppoe-wan" } meta l4proto udp fullcone`，并在 `forward_wan` 链首插入 `ct status dnat accept` 放行被 Fullcone DNAT 的入站包。只挂出站会让映射建立但外部陌生回包无法进入（实测 STUN 仍显示 NAT3）。关闭时执行 `/etc/init.d/firewall reload`，原生规则重载后这三条规则全部自动清除（零残留）。通过 UCI `config include` 注册钩子脚本（fw4 每次成功加载规则后自动调用），保证开启状态在防火墙重载后依然保持。模块不可用或干跑检查失败时自动回退原生 masquerade。
  - **NAT1 实测验证的两个关键点（踩坑提醒）**：
    1. **仅对 UDP 提供 Full Cone**：该实现源码明确只对 UDP 做端点无关映射与过滤（EIM+EIF），TCP/ICMP 等非 UDP 协议保持普通 masquerade 行为。标准 STUN（UDP）或主机 UDP NAT 测试有效；若软件按 TCP 检测，结果不会是 Full Cone。
    2. **重测前重启检测软件或换新 socket**：切换开关时，conntrack 中已建立的旧 UDP 会话（默认超时 30–120 秒）仍按旧映射状态工作。若测试软件复用旧 socket/旧五元组，即使规则已改也会测出旧的 NAT3。**切换开关后请彻底关闭并重新打开检测软件（或等 1–2 分钟旧 UDP 会话超时）再测**。用标准 RFC 3489 双地址 STUN（需先向主地址请求后、在未联系备用地址前发 `CHANGE-REQUEST`）实测，连续 3 次全新 socket 均稳定测得 NAT1（Full Cone）。
  - **网页开关**：利用 LuCI 插件式扩展（新增 `menu.d` JSON、`view/nat1.js` 视图、`acl.d` 权限文件，**零修改 LuCI 原文件**）在「网络 → NAT1 开关」提供中文开关页面；ACL 精确只放行 `/usr/sbin/nat1-switch status` / `on` / `off` 三条固定命令。
- **NAT1 与 NAT3 区别速记**：两者同属锥形 NAT（公网映射端口固定复用，不是对称型 NAT4），差别只在过滤规则——NAT1 允许任何公网主机向映射端口发包进来；NAT3 只允许内网先联系过的 `(IP, port)` 回包进来（NAT3 入站收敛安全性更高）。连官方服务器的网游对两者不敏感，P2P 打洞/主机 NAT 检测更偏好 NAT1。

### 3.10 LuCI 插件式加纯文字温度显示（不磨损闪存）

- 现代 LuCI 的「状态 → 概览」由 `view/status/index.js` 驱动，它会自动扫描并加载 `/www/luci-static/resources/view/status/include/*.js`（无需改原文件）。
- 新增 `15_temperature.js`（原生 `baseclass` 面板，一行纯文字，由 LuCI 原生轮询刷新），数据由一个小 procd 服务每 15 秒生成一次写入 **`/tmp`（tmpfs 内存盘）**，通过 `/www/cgi-bin/` 下只输出该文本的极简 CGI 提供网页读取。
- **闪存寿命原则**：状态类秒级更新数据一律写 `/tmp`，绝不每隔十几秒往 overlay UBIFS 闪存写文件。

---

## 4. 镜像文件说明与刷机红线

### 4.1 `factory.ubi` 与 `sysupgrade.bin` 的区别

| 对比项 | `factory.ubi` | `sysupgrade.bin` |
|---|---|---|
| 本质 | UBI 镜像（首 4 字节 **`UBI#`**） | OpenWrt 升级包（tar 打包内核 + rootfs 元数据） |
| 谁使用它 | **U-Boot 救援网页**（底层直接擦写 `rootfs` MTD 分区） | **运行中的本固件系统**（LuCI 升级页或 `sysupgrade` 命令） |
| 使用场景 | **首次刷机 / 换系统**（从 ImmortalWrt 或其它系统切入） | **已运行本固件后，未来升级新版本**（同版本无需重复刷） |
| 是否需要断电进 U-Boot | 是（断电按住 Reset） | 否（正常开机系统内升级） |
| 会不会动 U-Boot/env/ART | 不会（只写 `0x900000` 起始的 `rootfs` 区域） | 不会（`CI_UBIPART="rootfs"` + `nand_do_upgrade` 只写 rootfs UBI 卷） |

**一句话**：首刷只用 `factory.ubi`；刷完就已经是最新系统，**不需要紧接着再刷 `sysupgrade.bin`**。

### 4.2 `build-r15-a1` 固件校验值

- `factory.ubi`：
  - 大小：**13,107,200 字节（12.5 MiB）**，首 4 字节 `UBI#`
  - SHA-256：`5e3a07e32506831312b8e281f45191ad91875b2c1c00c3e7f4f36d975f920346`
- `sysupgrade.bin`：
  - 大小：12,257,542 字节（11.7 MiB）
  - SHA-256：`fe9e6f2c8be759de186fce9a60eb2a5e09a327281e3cfc7947d83984970b301a`
- 建议下载后先用 `SHA256SUMS` 本地校验哈希一致再操作。

### 4.3 U-Boot 救援网页刷机五条铁律（反汇编与实测结论）

1. 本机 U-Boot 为 pepe2k `uboot2.0`（版本 `23.11.28`），救援页地址 `192.168.1.1`，**无 DHCP**，电脑须手动设静态 IP（如 `192.168.1.66/24`）。
2. **进入方法**：拔掉电源等 5 秒 → 按住机身 Reset 小孔内微动开关不松 → 通电保持约 10 秒后松开 → 浏览器无痕窗口打开 `http://192.168.1.1`（看到极简英文上传页才是进了 U-Boot，若还是旧 LuCI 中文登录页说明没进救援，重新断电按 12–15 秒重试）。
3. **只上传 `factory.ubi`**（首字节 `UBI#`）。上传后 U-Boot 执行 `nand erase 0x900000 0x6e00000` 和 `nand write ... <filesize>` 并自动重启。
4. **绝对禁止**：
   - 禁止上传 `sysupgrade.bin`（FIT/tar 格式走错分支或刷坏分区）；
   - 禁止上传任何 raw MTD 分区备份或大于 **50 MB** 的文件（网页上传 RAM 缓冲区距离 U-Boot 自身代码仅约 **82 MiB**，超大文件会覆盖 U-Boot 代码变砖）；
   - 禁止点击网页上的任何 `U-Boot update` / `ART update` 类按钮；
   - 上传后至自动重启前绝不拔电源、不按 Reset。
5. **等待时间**：点上传后去等满 **4 分钟**。中途网页进度停住或变成“无法访问此网站”是刷完重启的正常现象，不要慌着重刷或断电。
6. **安全边界**：绝不重刷 U-Boot、不改 MIBIB、不动 BOOTCONFIG、不写 `mtd10` env、不碰 ART。旧 ImmortalWrt 回滚镜像只在本地私有备份保管，不上传公开仓库。

---

## 5. 首刷后配置与安全默认

- **首启默认安全状态**：
  - **Wi-Fi 射频默认关闭**（`radio0.disabled='1'`，无线接口 `disabled='1'`、`encryption='none'`）——开机不会广播任何无密码开放 Wi-Fi；
  - **root 密码初始为空**（Dropbear 允许内网密码登录），**请先用网线连 LAN 口登录并立即设密码**；
  - LAN 地址 `192.168.1.1/24`，LAN 口（`lan1/lan2/lan3`）不挑口，唯独不要插错 WAN 口。
- **推荐首次配置顺序（有线 LAN 连接）**：
  1. 打开 `http://192.168.1.1`，用户名 `root`、密码留空登录；
  2. 进入 **系统 → 管理权** 设置强 root 密码并保存并应用；
  3. **网络 → 接口 → WAN**：协议改为 `PPPoE`，填宽带账号密码（建议复制粘贴），IPv6 保持默认自动，保存并应用；
  4. **网络 → 无线**：编辑 `762_2.4G` → 「无线安全」选 `WPA2-PSK/WPA3-SAE Mixed Mode`、填 Wi-Fi 密码、`802.11w 管理帧保护` 选 **可选**，保存并应用；回到无线列表点该行的 **启用** 按钮打开射频；
  5. 需要固定内网 IP 的设备在 **网络 → DHCP → 租约** 添加静态绑定。
- **静态 DHCP 租约实用建议（踩坑提醒）**：
  - 在 `dnsmasq` 中，**不要把一台设备的有线 MAC 和无线 MAC 填进同一个 `host` 记录的两个 MAC 字段里绑同一个 IP**——实测会导致接口匹配失效而落入动态地址池。正确做法是**一个 MAC 一条独立 `host` 记录**，并分配互不冲突的 IP。
  - 手机开“随机 MAC / 私有地址”连 Wi-Fi 时，DHCP 看到的是它的随机 MAC，静态绑定要以手机当前实际使用的那个 MAC 为准。

---

## 6. 日常使用、扩展与维护指南

- **系统与软件包“稳定不追新”原则**：
  - 本固件基于 OpenWrt `SNAPSHOT` 锁定基线，官方软件源每天滚动重编。**平时不要在 LuCI 软件包页点“全部升级”**——把滚动编译的包混进锁定内核/库环境容易引发依赖问题。跑得稳完全不需要升级；需要新版系统时重编固件后用 `sysupgrade.bin` 整包升级最干净。
  - 日常只装需要的单个软件包即可；**内核模块（`kmod-*`）必须与本机内核严格匹配**，不要强装其他来源的 kmod。
- **签名 kmod 源（默认 47 个模块已全部内置，平时不用动）**：
  - 路由器 `/etc/apk/repositories.d/customfeeds.list` 写入：
    `https://sunset1014.github.io/openwrt-rax3000qy-custom/kmods/packages.adb`
  - 若路由器直连 GitHub Pages 因 IPv6 链路被重置报 TLS 错误，在 `/etc/hosts` 固定官方 IPv4（见 3.8 节），随后运行 `apk update`（不要加 `--allow-untrusted`）。
- **NAT1（Full Cone NAT）扩展与开关**（已通过 `nat1-addon-r15-a1` 装好或自行构建安装后）：
  - **网页开关（推荐）**：LuCI 菜单 **网络 → NAT1 开关**（窄屏/手机先点右上角「菜单」展开），点「开启 NAT1」或「关闭 NAT1（恢复默认 NAT3）」立即生效。安装包源自分支 `feat/nat1-addon-build` 的工作流 `build-nat1-addon.yml`（或 Release `nat1-addon-r15-a1` 的签名包）。
  - **SSH 命令开关**：`nat1-switch on` / `nat1-switch off` / `nat1-switch status`。
  - **注意**：NAT1 模块与特定内核 `.vermagic` 哈希绑定。以后若用 `sysupgrade.bin` 升级了系统内核版本，需要为新内核重新编译匹配模块再安装（未升级固件则一直有效）。
- **对外服务与远程访问边界**：默认外网无法主动连入路由器或内网设备（安全默认）。本固件按极简需求不预置端口转发/UPnP；局域网内任何连上 Wi-Fi 或有线 LAN 的设备均可打开 `http://192.168.1.1` 管理路由器，不建议把 LuCI 直接暴露到公网。
- **测速与诊断工具**：固件已内置 `iperf3` 与 `ethtool`（不运行时零后台开销）。用 `ethtool lan2` 可看协商速率：`Speed: 1000Mb/s, Duplex: Full` 为千兆；若端口本身通告支持千兆但只协商 `100Mb/s`，检查网线是否 8 芯全通/水晶头线序，或确认对端设备（如部分电视/机顶盒）本身是否只有百兆网卡。
- **内存读数说明**：跑完大流量测速后，若 `MemAvailable` 显示偏低（例如 20–30MB），先查看 `/proc/meminfo` 的 `AnonPages` 与 `Committed_AS`——在本固件中它们始终只有几 MB 到十几 MB，说明“占用”主要是内核 Wi-Fi DMA `page_pool` 缓冲页复用驻留，不是进程泄漏，无需运行任何“定时清缓存（drop_caches）”脚本（清了反而让 Wi-Fi 重新分配缓冲影响吞吐）。

---

## 7. 实机压测与性能验证结论

本固件在真机上完成了多项实测验证：

- **近 20 分钟双向满负荷 Wi-Fi 压测**（笔记本 ↔ 路由器内网 `iperf3 --bidir` 双向打流）：
  - SoC 与 Wi-Fi 射频温度从 **51°C** 缓慢升至 **峰值 56°C** 并达到热平衡（ΔT 约 38°C）；
  - 射频 `ath11k_thermal` `cur_state` **全程恒为 0**（零限流、零降速），CPU 双核恒定 **1008 MHz**；
  - 期间日志无 `thermal-guard` 触发记录，无 Wi-Fi 驱动 assert/崩溃、无 OOM、无内核 panic/call trace。
- **CPU 余量**：压测时双核 CPU 平均占用约 36.6%，软中断 `sirq` 平均约 23.8%，仍有超过 60% CPU 余量。
- **吞吐参考**（20 MHz `HE20`、密集邻频环境下，随具体环境变化）：
  - 上行（客户端 → 路由器）稳定约 134–169 Mbps（平均约 149 Mbps）；
  - 单方向基线下行约 154–166 Mbps；
  - 双向同时打流总吞吐正常段稳定在约 177–212 Mbps，无热衰减。
- **重连稳定性**：压测中途人为断开客户端 Wi-Fi 约 30 秒后，客户端自动重连恢复满速协商（286.7 Mbps、PMF `MFP: yes`），外网转发正常。
- **闪存健康**：UBI 实测 `0` 坏块、最大擦写计数极低（个位数），`/overlay` 空间余量充足。
- **端口与公网**：真机验证 WAN 口与 LAN1/LAN3 千兆协商正常；PPPoE 获得运营商公网 IPv4（非 `100.64.x.x` CGNAT，与出口实测公网 IP 一致），IPv6 获取公网 `/60` 前缀委托并正常 SLAAC/DHCPv6 下发。
  - 注：电信动态公网 IP 在 PPPoE 重新拨号后会变化（这是正常现象，IP 仍属公网地址段）。

---

## 8. 已知无害日志提示速查

下面这些都是本平台实测确认**完全无害**的内核/系统提示，看到不用紧张：

| 日志内容 | 原因说明 | 是否需要处理 |
|---|---|---|
| `psci: [Firmware Bug]: failed to set PC mode: -1` | 原厂 SBL 不支持内核请求的 PSCI 电源折叠模式设置，上游 IPQ5018 通用提示 | 不需要 |
| `ubi: mtd15 is already attached to ubi0` / `UBI error: cannot attach mtd15` | U-Boot 环境 `bootargs` 与 DT `bootargs-append` 都带了 `ubi.mtd=rootfs`，第二次重复 attach 同一分区被跳过；首次 attach 和 `root=/dev/ubiblock0_1` 挂载完全正常 | 不需要（不值得为重刷改启动参数） |
| `check access for rdinit=/init failed: -2, ignoring` | OpenWrt 早期 init 挂载检查标准提示 | 不需要 |
| `gpio_button_hotplug: loading out-of-tree module taints kernel` | OpenWrt 官方按键热插拔外部模块固有标记 | 不需要 |
| `qcom_snand ... Warning: due to hw limitation, the reported number of the corrected bits may be inaccurate` | 高通 QPIC 控制器驱动对 Dosilicon 颗粒通用提示 | 不需要 |
| `overlayfs: null uuid detected in lower fs...` | squashfs 无 UUID 时 overlayfs 自动回退标准提示 | 不需要 |
| `odhcpd: No default route present, setting ra_lifetime to 0` / `rfc9096: br-lan: piofile updated` | WAN 重拨换 IPv6 前缀瞬间撤回旧前缀路由的标准保护流程（RFC 9096） | 不需要（旧 `deprecated` IPv6 到期自动消失） |
| `dnsmasq: possible DNS-rebind attack detected: ...` | `rebind_protection` 拦截了某域名解析到内网 IP 的应答（安全功能正常工作），偶发某个备用 NTP 域名属正常拦截 | 不需要（主时间源正常即可） |
| `/etc/rc.d/S19wpad` 链接存在但无 `wpad` 进程 | `hostapd-common` 自带的 init 包装脚本，因系统未装 `wpad` 二进制而直接退出，不占运行内存 | 不需要 |

---

## 9. 仓库结构与自动化构建

```
.github/workflows/
  build.yml            # 主固件手动构建工作流（支持预检 prepare_only、正式编译、Release 与签名源发布）
  publish-kmods.yml    # 只发布签名 kmod 源到 gh-pages 的工作流（含与指定 Release 严格对齐门禁）
patches/               # 板级内核/DTS/打包补丁（0001 DTS/2.4G/ECC/校准, 0002 包, 0003 sysupgrade, 0004 caldata 兜底, 0005 JFFS2 off）
target-overlay/        # 覆盖到 OpenWrt 源码树的 target 文件
package/
  ipq-wifi-cmcc_rax3000q/   # 定制 BDF 包（install-overlay 方式交付）
  luci-theme-maofan/        # vendor 的 maofan 纯主题
files/                 # rootfs overlay（99-rax3000q-defaults 首启派生 MAC 与默认安全配置、thermal-guard、sysctl 等）
configs/seed.config    # 最小种子配置
scripts/
  prepare-source.sh    # 锁 commit/feeds、打补丁、生成 .config、运行严格配置检查
  prepare-checks.sh    # 预检：工具链/内核 dtb/补丁 0960/hostapd SAE 等编译与语义核验（不产固件）
  verify-rootfs.sh     # 正式固件 rootfs 严格验收
  verify_config.py / verify_dtb.py / verify_bdf.py / verify_luci_sources.py
  publish-pages.sh     # 签名 packages.adb 索引与 gh-pages 发布（含密钥指纹一致性门禁）
```

- **工作流触发**：`build.yml` 与 `publish-kmods.yml` 只通过手动 `workflow_dispatch` 触发。建议先跑 `prepare_only=true` 预检（只编译核验不产镜像），确认无误后再 `prepare_only=false` 正式构建。
- **分支说明**：NAT1 免重刷扩展模块的独立构建工作流（`build-nat1-addon.yml`）放在分支 **`feat/nat1-addon-build`** 上维护，只影响独立 Release `nat1-addon-r15-a1`，不改动主分支默认固件构建逻辑。

---

## 10. 隐私与安全边界

- 本公开仓库、GitHub Release、gh-pages 及固件内部**绝不包含**：
  - PPPoE 宽带账号密码、Wi-Fi 密码、用户自定义 root 密码；
  - 用户真实设备的 MAC 地址、个体派生出的完整 MAC、公网 IP 或任何 MTD 备份镜像。
- 固件内默认不预置个人凭据或静态租约；所有密码与拨号信息均在首刷后由用户在本地内网自行设置。
- 回滚用旧系统镜像及用户私人备份属于个人私有文件，仅保存在用户本地私有目录，不上传本项目公开渠道。

---

---

## English Documentation

# Custom OpenWrt for CMCC RAX3000Q / QY (2.4 GHz Only · Low RAM Footprint · Thermal Control Without Full-Load Throttling)

Customized **pure upstream OpenWrt** firmware for the second-hand China Mobile **CMCC RAX3000Q / RAX3000QY** (Qualcomm IPQ5018, 256 MiB RAM, Dosilicon DS35M1GA SPI-NAND). The goal is not to pile on plugins, but to build a clean, lightweight, stable 2.4 GHz main router with full RF performance.

- **Firmware Releases (`factory.ubi` / `sysupgrade.bin`)**: [Releases · `build-r15-a1`](https://github.com/Sunset1014/openwrt-rax3000qy-custom/releases/tag/build-r15-a1)
- **Optional NAT1 Fullcone Addon (no firmware reflash required)**: [Releases · `nat1-addon-r15-a1`](https://github.com/Sunset1014/openwrt-rax3000qy-custom/releases/tag/nat1-addon-r15-a1)
- **Online Signed kmod Feed (optional backup repo)**: `https://sunset1014.github.io/openwrt-rax3000qy-custom/kmods/packages.adb`

### Table of Contents (English)

1. [Design Priorities & Baseline](#1-design-priorities--baseline)
2. [Hardware Facts & Board Adaptation](#2-hardware-facts--board-adaptation)
3. [Core Customizations & Field Lessons Learned](#3-core-customizations--field-lessons-learned)
4. [Image Types & Flashing Red Lines](#4-image-types--flashing-red-lines)
5. [First Boot & Secure Defaults](#5-first-boot--secure-defaults)
6. [Daily Usage, Extensions & Maintenance](#6-daily-usage-extensions--maintenance)
7. [Real-Hardware Stress Test & Benchmarks](#7-real-hardware-stress-test--benchmarks)
8. [Known Benign Kernel / System Log Messages](#8-known-benign-kernel--system-log-messages)
9. [Repository Layout & Automated Builds](#9-repository-layout--automated-builds)
10. [Privacy & Security Boundaries](#10-privacy--security-boundaries)

---

## 1. Design Priorities & Baseline

### 1.1 Four Priorities (strictly ordered)

1. **Fast, stable 2.4 GHz Wi-Fi (5 GHz completely removed)**
2. **Low memory footprint with generous free headroom**
3. **Thermal control without sacrificing full performance (CPU never throttles; only radio duty cycle is limited at extreme temperatures)**
4. **Minimalism — zero background bloat**

### 1.2 Software Baseline (all commits pinned exactly)

- **Source**: upstream `openwrt/openwrt` `main` pinned at commit `dc90bac4ce4525d56c87a16a49ea81c9a59a40aa` (shallow builds report revision `r0-dc90bac`, Linux kernel `6.18.71`).
- **Feeds (only two)**:
  - `packages`: `239931a05db436c129b508d421ab9aa385953b01`
  - `luci`: `9e20a76d20622946096bccacbe4557ddcc2adcd2`
- **Networking stack**: **No NSS/ECM vendor stack.** Uses upstream `stmmac` (`DWMAC_IPQ5018`) + `qca8k` DSA switch driver + upstream `ath11k` (`kmod-ath11k-ahb`). Software flow offloading enabled (`flow_offloading='1'`), hardware offload disabled (`flow_offloading_hw='0'`).
- **CPU clock**: Upstream patch `0912` removes the lag-inducing 800 MHz OPP. Both cores run at a fixed full-rated **1008 MHz** (`scaling_min_freq = scaling_max_freq = 1008000`) — no overclocking, no downclocking.

---

## 2. Hardware Facts & Board Adaptation

- **SoC / RAM**: IPQ5018 (2× Cortex-A53 @ 1008 MHz), 256 MiB DRAM.
- **Switch**: External QCA8337 switch chip. Under new DSA networking: `wan` plus `lan1`, `lan2`, `lan3` (three bridged LAN ports, isolated WAN).
  - Legacy ImmortalWrt `eth0`/`eth1` `swconfig` configurations **cannot be copied directly** (different interface model).
- **NAND flash**: Dosilicon **DS35M1GA** (128 MiB SPI-NAND), manufacturer ID `0xE5`, readid `0x21`, ECC4/512 (64-byte OOB), zero bad blocks observed. Kernel patch `0960` adds support; DTS sets `nand-ecc-step-size = <512>` and `nand-ecc-strength = <4>`.
  - Kernel `qcomsmempart` lowercases MTD labels: the ART partition appears as **`0:art`** in OpenWrt (vs `0:ART` in some vendor builds), size `1 MiB` (`mtd13`); `rootfs` (`mtd15`) is `110 MiB`.
- **ART factory data quirks**: ART bytes `0x0–0xFFF` are all `FF` (no factory MAC address), and the SoC serial number reads `"0"` (unusable). The 2.4 GHz RF calibration blob lives at **`0:art` offset `0x1000`, length `128 KiB` (`0x20000`)**.
- **MTD red lines**: U-Boot (`0:appsbl` / `mtd11`), MIBIB, `BOOTCONFIG`, environment (`mtd10` `0:appsblenv`) and **ART (`mtd13`)** must never be rewritten or modified.

---

## 3. Core Customizations & Field Lessons Learned

### 3.1 2.4 GHz-only DTS, Q6 Memory Layout & Calibration

- **5 GHz fully removed**: No `ipq5018-qcn6122.dtsi` (no QCN6122 `wifi1`/`wifi2` nodes), `pcie1` explicitly `disabled`, no legacy `qcom,bdf-addr`.
- **Memory carveouts**:
  - Single PD `q6_region` of **27 MiB**;
  - `tz_region` expanded to **4 MiB** (ends at `0x4b000000`, without overlapping Q6);
  - Appended bootargs include `swiotlb=1 coherent_pool=2M` (reduces DMA pool overhead).
  - `q6v5_wcss` loads the single-PD firmware pair `q6_fw.mdt` + `m3_fw.mdt` (`ath11k-firmware-ipq5018`), with `&wifi` `status = "okay"`, `qcom,rproc = <&q6v5_wcss>`, `fw-memory-mode = <2>`, `ieee80211-freq-limit = <2400000 2483000>`, and calibration variant `CMCC-RAX3000Q`.
- **Calibration without touching MAC or RF parameter tables**:
  - Primary path uses DTS `nvmem` `calibration` cell reading raw 128 KiB from `0:art` `0x1000`, passed unmodified to the firmware.
  - Fallback script `11-ath11k-caldata` runs only `caldata_extract "0:art" 0x1000 0x20000` — **never calls `ath11k_patch_mac`**.
  - **Lesson learned**: Forcing MAC modification via `ath11k_patch_mac` corrupts the RF parameter table layout, causing Q6 `phyrf_reset.c` assertions or WMI-ready timeout `-110`.
- **Result**: Kernel-visible `MemTotal` is about **198 MiB** (`202956 kB`); user-space processes consume only a few MB of anonymous memory in idle state.

### 3.2 BDF (`board-2.bin`) Packaging & `apk` File Ownership Conflict

- Package `package/ipq-wifi-cmcc_rax3000q` ships a custom BDF `board-2.bin` (full container 655,724 bytes, SHA-256 `1452c687c698e7af6f5499839446132aa9ee2d9d858440e9b274bf63c06611ee`; embedded standard 2.4 GHz BDF payload is 131,072 bytes).
- **Pitfall**: Installing directly into `/lib/firmware/ath11k/IPQ5018/hw1.0/board-2.bin` via normal `INSTALL_DATA` collides with `ath11k-firmware-ipq5018` owning the same path, causing `apk` file-ownership errors.
- **Solution**: Use the official `ipq-wifi` **`install-overlay`** approach — stage the file under the package's internal `/rootfs-overlay/...` directory; OpenWrt's `default_postinst` overwrites the target rootfs *after* all `.apk` extraction finishes, then removes the temporary overlay directory. `scripts/verify-rootfs.sh` asserts the final BDF SHA matches and `/rootfs-overlay` is absent.

### 3.3 Wireless Driver, Authentication & Security

- Uses `hostapd-basic-mbedtls` (no `wpa_supplicant`, no `wpad` daemon).
- Verified compiled-in support for SAE (`CONFIG_SAE=y`), mbedtls TLS and PMF (`ieee80211w`), giving native:
  - Encryption `sae-mixed` (shown in LuCI as English `WPA2-PSK/WPA3-SAE Mixed Mode`)
  - PMF `ieee80211w = '1'` (Optional — recommended over `2` / required for legacy IoT compatibility)
  - Country code `CN`, `HE20` (20 MHz bandwidth — best for crowded 2.4 GHz), default SSID `762_2.4G`, initial channel `1` (can be pinned to the cleanest of 1/6/11 after local testing).
- `MAC80211_MESH` and `DEBUGFS` disabled. LuCI is pure ucode/JS — **no Lua runtime**.
- Simplified Chinese i18n packages: `luci-i18n-base-zh-cn`, `luci-i18n-firewall-zh-cn`, `luci-i18n-package-manager-zh-cn`.
- Default theme **maofan 1.3.6** (vendored in `package/luci-theme-maofan` with local wallpaper only, zero online resource fetching; minimal cleanup of unused buttons/links), with `luci-theme-bootstrap` kept as fallback.

### 3.4 Memory & Thermal Policy (Strategy A: `thermal-guard`)

- **RAM cushion**: `zram-swap` (lzo, ~`MemTotal/2` ≈ 99 MiB capacity, allocated on demand) plus sysctl `vm.percpu_pagelist_high_fraction=100` (reduces per-CPU page caching, preserves upstream `min_free_kbytes` safety margins).
- **Thermal principle**: `thermal-guard` (`ash` loop managed by `procd`, script `/usr/sbin/thermal-guard.sh`, config `/etc/config/thermal_guard`) never intervenes during normal operation:

  | Parameter | Value |
  |---|---|
  | Poll interval / hysteresis | 30 s / 5°C recovery hysteresis |
  | Idle/normal state | `ath11k_thermal` `cur_state = 0` (0% TX duty-cycle off, full speed), CPU fixed at 1008 MHz |
  | SoC max temperature thresholds | ≥ 92°C → 15% OFF; ≥ 96°C → 35% OFF; ≥ 100°C → 60% OFF |
  | Wi-Fi radio temp (`ath11k_hwmon`) | ≥ 88°C → 15% OFF; ≥ 93°C → 35% OFF; ≥ 97°C → 60% OFF |
  | Service stop | Automatically resets `cur_state = 0` |

- **Summer extrapolation**: Chip temperature scales roughly as ambient temperature + delta-T. With measured full-load ΔT of ~36–38°C (peak 56°C at ~18°C ambient), an ambient temperature of 37°C extrapolates to roughly 75–80°C under load — still below the 88°C first threshold. Avoid enclosed cabinets or stacking on top of a hot ONT modem.

### 3.5 Deterministic Locally Administered MACs (Handling Blank Factory MACs)

With ART MAC bytes set to `FF` and SoC serial `"0"`, the chipset default MAC can collide across identical units. The one-shot first-boot script `99-rax3000q-defaults` (deletes itself after running) hashes 128 KiB of calibration data at `0:art` `0x1000` to derive a stable, unique `02:` locally administered MAC:

- LAN = `base`, WAN = `base+1`, 2.4 GHz Wi-Fi = `base+2`.
- Written into standard UCI options (`network.lan.macaddr`, `network.wan.macaddr`, `wireless.default_radio0.macaddr`), persistent across reboots without modifying ART.
- Note: Under upstream DSA bridge defaults, `br-lan` and slave `lanX` MAC addresses may display the switch driver default MAC at runtime (harmless for forwarding and IPv6 gateway operation); WAN, `eth0`, and Wi-Fi use the derived MACs. Runtime bridge MAC override is intentionally avoided to prevent IPv6 RA link-local gateway address churn.

### 3.6 Networking, PPPoE & IPv6 Pitfalls

- LAN `192.168.1.1/24` (`ip6assign='60'`), bridge ports `lan1 lan2 lan3`, dedicated `wan` device.
- PPPoE via `ppp` + `ppp-mod-pppoe`, MTU/MRU 1492, `mtu_fix='1'` (MSS clamping).
- **Redial holdoff (`holdoff`)**: ISPs (e.g., China Telecom BRAS/RADIUS) often reject rapid redials after an unexpected drop with `RADIUS-0036: Duplicate dialing time is too short`. Setting `uci set network.wan.holdoff='15'` (config commit only, applies on next dial) gives the old session 15 seconds to release on the ISP side.
- **IPv6 PPPoE pitfall (important)**:
  - In modern `netifd`, the PPPoE `wan` interface negotiates IPv6CP itself and spawns a dynamic child interface **`wan_6`** (`proto: dhcpv6`, `l3_device: pppoe-wan`), which requests the IPv6 prefix delegation (PD) over the PPP tunnel.
  - **Do not keep a separate static `network.wan6`** (`device='wan'`, `proto='dhcpv6'`): it spawns an extra `odhcp6c` process on the bare physical `wan` interface that stays stuck in `up=false, pending=true` forever. Clean it up with `uci delete network.wan6 && uci commit network && ifdown wan6` (the PPP-derived `wan_6` is unaffected).
  - LAN RA / DHCPv6 server is enabled with SLAAC (`ra_slaac='1'`). When an ISP redial assigns a new PD prefix, `odhcpd` deprecates the old prefix per **RFC 9096** (`preferred_lft 0`) until its valid lifetime expires ~15 minutes later; messages like `No default route present, setting ra_lifetime to 0` and `rfc9096` are part of that standard deprecation process.
- **Firewall defaults**: Global `input='REJECT'`, `forward='REJECT'`; WAN zone `input='REJECT'`, `forward='DROP'`, `masq='1'`, and **zero port forwards (`redirect`)**. `dnsmasq` DNS-rebind protection (`rebind_protection`) is enabled.

### 3.7 Choosing 2.4 GHz Channels from Real Measurements (Don't Trust Channel Math Alone)

- Always use non-overlapping orthogonal channels **1 / 6 / 11** with **`HE20`** (20 MHz). Avoid 40 MHz in 2.4 GHz and non-standard overlapping channels.
- **Throughput beats beacon RSSI estimates**: Beacon signal strength alone doesn't capture real CCA channel contention. Compare 1/6/11 by running identical-method throughput tests (`iperf3 --bidir`) from the same client at the same time.
  - Real-world example in a dense apartment area: Channel 1 had 25 co-channel APs (strongest neighbor −37 dBm) and ~63.9% radio busy time. Head-to-head bidirectional tests measured ~181.5 Mbps combined on Channel 6, ~108.3 Mbps on Channel 1, and ~79.3 Mbps on Channel 11 (Channel 11 had zero co-channel APs but suffered heavy adjacent-channel interference). Channel 6 was pinned, along with `ieee80211w='1'`.
- **Two testing gotchas**:
  1. Windows firewall on Public networks **blocks inbound ICMP echo by default** — pinging the client from the router shows 100% packet loss even when connectivity is perfect. Judge channels by `iperf3` throughput and `iw ... survey dump` deltas, not client pings.
  2. Intel AX200 adapters on Windows power-saving profiles toggle SMPS (`STA-OPMODE-SMPS-MODE-CHANGED` logs), so instantaneous reported link rates fluctuate between 149.3 and 286.7 Mbps when idle and ramp up under load. This is normal NIC behavior.
- RF environments change with neighbors' schedules (evenings are busier). A well-tested fixed channel is more stable than `channel='auto'`.

### 3.8 Signed APK Packages, kmod Feed & Network Reachability Pitfalls

- `CONFIG_SIGNED_PACKAGES=y` is enabled with a dedicated public key at `/etc/apk/keys/public-key.pem`. The signing private key lives in GitHub Actions Cache (`openwrt-rax3000qy-apk-keypair-v1`) and is never committed to git.
- `scripts/publish-pages.sh` and `.github/workflows/publish-kmods.yml` enforce **three strict identity gates** before publishing:
  1. Built `.config` is byte-for-byte identical to the target Release's `config.buildinfo`;
  2. `kernel.version` matches the Release manifest `kernel` string (including `.vermagic` hash);
  3. DER fingerprints of the public key derived from `private-key.pem`, `public-key.pem`, and keys inside rootfs `/etc/apk/keys/` all match.
- **Pitfall 1 (ISP IPv6 reset to GitHub Pages)**: `sunset1014.github.io` resolves to both IPv4 (`185.199.108–111.153`) and IPv6 (`2606:50c0::/32`). Some ISPs' IPv6 international paths to GitHub Pages stall and get reset (`Connection reset prematurely`), causing `apk` (preferring IPv6) to report `TLS: server certificate not trusted` or `I/O error`, while IPv4 works fine.
  - **Fix**: Pin an official GitHub Pages IPv4 in router `/etc/hosts` (e.g., `185.199.108.153 sunset1014.github.io`) while keeping the HTTPS domain URL. TLS SNI and certificate hostname verification still apply normally, and `musl getaddrinfo` returns only IPv4 — `apk` CLI and LuCI Package Manager both work with strict signature verification (no `--allow-untrusted`).
- **Pitfall 2 (apk-tools 3.0 local repositories & upgrades)**:
  - OpenWrt now uses `apk-tools 3.0` (ADB indexes). Passing a bare directory to `--repository /tmp/pkgs` makes apk look for legacy `APKINDEX.tar.gz` and ignore `packages.adb`.
  - **Correct usage**: Point `--repository` directly to the **`packages.adb` file** (`--repository /tmp/pkgs/packages.adb`) — this loads the signed ADB index offline with full signature verification (no `--allow-untrusted`).
  - To upgrade an already-installed package (e.g., `r1` → `r101`), you **must specify the exact version** (`'nftables-json=1.1.7-r101'`) or pass `--upgrade`. Passing only the package name `nftables-json` makes apk treat `r1` as already satisfying the requirement and skip the upgrade.
- After flashing, if Windows `ssh` complains `REMOTE HOST IDENTIFICATION HAS CHANGED`, run `ssh-keygen -R 192.168.1.1` first.

### 3.9 Adding Toggleable NAT1 (Full Cone NAT) Without Reflashing

- **Why prebuilt kmods won't work**: Upstream `packages` has no Fullcone kmod. Third-party prebuilt `kmod-*` files target a different kernel `.vermagic` hash (`kernel (~hash)`), so `apk` refuses them and forced loading fails or panics. The legacy `nft-fullcone` repo is archived; kernel-patch Fullcone approaches alter `nf_conntrack` structures, requiring replacement of live core modules (essentially a kernel reflash).
- **Verified reflash-free approach (implemented here)**:
  - Using the exact firmware source commit, feeds, and `.config`, cross-compile the **standalone kernel module** `nft_fullcone.ko` (source `fullcone-nat-nftables/nft-fullcone` commit `07d93b6` + maintained community compatibility patches), and sign an APK repository index `packages.adb` with the firmware's own private key. Also rebuild matching versions of `libnftnl` (`1.3.2`) and `nftables` (`1.1.7`) with the `fullcone` syntax patches at higher release numbers (`r101`). All three install as normal `.apk` packages — **no firmware reflash**.
  - When the kernel lacks `CONFIG_NF_CONNTRACK_EVENTS`, guard all event-notifier code in the module with `#ifdef CONFIG_NF_CONNTRACK_EVENTS`, drop the restrictive `KCONFIG` event checks in the package Makefile, remove `-Werror`, and compile with `KCFLAGS=-Wno-error`.
  - **Toggle design — zero changes to `firewall4` files**: Full Cone requires **both directions**. Outbound: atomically replace `masquerade` in `srcnat_wan` with `fullcone` (`nft replace rule`). Inbound: also insert `meta nfproto ipv4 iifname { "wan", "pppoe-wan" } meta l4proto udp fullcone` into prerouting chain `dstnat`, plus `ct status dnat accept` at the head of `forward_wan` to allow Fullcone-DNATed packets. Hanging `fullcone` on postrouting only builds mappings without letting unsolicited inbound packets through (measured as NAT3 via STUN). OFF runs `/etc/init.d/firewall reload`, which restores native rules and clears all three rules with zero residue. A UCI `config include` hook (invoked by `fw4` after every ruleset load) keeps NAT1 applied across firewall reloads while enabled, and reverts safely if the module or dry-run check fails.
  - **Two critical verification notes for NAT1 (tested lessons)**:
    1. **UDP-only Full Cone**: This implementation provides EIM+EIF for **UDP only** (TCP/ICMP remain normal masquerade). Standard UDP STUN / console NAT tests apply; tools testing TCP NAT will not report Full Cone.
    2. **Restart the tester or use a fresh socket before retesting**: Existing UDP conntrack entries (default timeout 30–120 s) keep their old NAT mapping when you flip the switch. A tester reusing the same socket/5-tuple will still report the old NAT3 even after rules update. **Fully quit and reopen your NAT test tool (or wait 1–2 minutes for old UDP conntrack entries to expire) after toggling**. Verified with strict RFC 3489 `CHANGE-REQUEST` (sent *before* ever contacting the alternate address on a brand-new socket): 3/3 fresh sockets consistently measured **NAT1 (Full Cone)**.
  - **LuCI web switch**: Added plugin-style (new `menu.d` JSON, `view/nat1.js` view, and `acl.d` ACL file — **zero edits to existing LuCI files**) under **Network → NAT1 Switch (网络 → NAT1 开关)**. The ACL grants `file.exec` strictly for the three exact strings `/usr/sbin/nat1-switch status`, `on`, and `off` — no arbitrary commands.
- **NAT1 vs NAT3 summary**: Both are Cone NAT (reusing external ports rather than Symmetric NAT4); the difference is filtering. NAT1 allows any external host to send packets to your mapped port once created; NAT3 only accepts replies from endpoints your LAN host contacted first. Client-server games behave identically; P2P NAT traversal and console NAT-type checks prefer NAT1, while NAT3 offers tighter unsolicited inbound filtering.

### 3.10 LuCI Plugin-Style Plain-Text Temperature Display (NAND-Safe)

- Modern LuCI's Status Overview (`view/status/index.js`) automatically loads every `.js` file in `/www/luci-static/resources/view/status/include/`. Dropping in `15_temperature.js` adds a native panel with a single plain-text temperature line — no edits to LuCI core files.
- A tiny procd service writes the text line to **`/tmp` (RAM tmpfs)** every 15 seconds, served to the browser through a minimal read-only CGI script under `/www/cgi-bin/`.
- **Flash longevity rule**: Never write fast-changing metrics to UBIFS `/overlay` every few seconds; keep them in `/tmp`.

---

## 4. Image Types & Flashing Red Lines

### 4.1 `factory.ubi` vs `sysupgrade.bin`

| Item | `factory.ubi` | `sysupgrade.bin` |
|---|---|---|
| Format | UBI image (magic bytes **`UBI#`**) | OpenWrt sysupgrade archive (tar with kernel, rootfs & metadata) |
| Flashed by | **U-Boot rescue web UI** (writes MTD `rootfs` partition directly) | **Running OpenWrt system** (LuCI flash page or `sysupgrade` CLI) |
| Use case | **First flash / switching OS** (from ImmortalWrt or vendor OS) | **Future upgrades once already running this custom firmware** (never flash same version right after first flash) |
| Requires U-Boot reset boot? | Yes (power off, hold Reset, power on) | No (upgrades inside running OS) |
| Touches U-Boot / env / ART? | No (only erases/writes `rootfs` starting at `0x900000`) | No (`CI_UBIPART="rootfs"` + `nand_do_upgrade` writes UBI volumes inside `rootfs` only) |

### 4.2 Checksums for `build-r15-a1`

- `factory.ubi`:
  - Size: **13,107,200 bytes (12.5 MiB)**, starts with `UBI#`
  - SHA-256: `5e3a07e32506831312b8e281f45191ad91875b2c1c00c3e7f4f36d975f920346`
- `sysupgrade.bin`:
  - Size: 12,257,542 bytes (11.7 MiB)
  - SHA-256: `fe9e6f2c8be759de186fce9a60eb2a5e09a327281e3cfc7947d83984970b301a`
- Always verify local downloads against `SHA256SUMS` before flashing.

### 4.3 U-Boot Rescue Web UI — Five Hard Rules (from reverse engineering & real tests)

1. The stock U-Boot is pepe2k `uboot2.0` (`23.11.28`). Rescue page is at `192.168.1.1` with **no DHCP server** — assign a static IPv4 on your PC (e.g., `192.168.1.66/24`).
2. **Enter rescue mode**: Unplug power, wait 5 s → hold the Reset microswitch down → plug power back in while holding ~10 s → release Reset → open `http://192.168.1.1` in a browser incognito window. You must see a minimal English upload page (if the old LuCI login page appears, you missed rescue mode — retry holding Reset 12–15 s).
3. **Upload ONLY `factory.ubi`** (starts with `UBI#`). U-Boot performs `nand erase 0x900000 0x6e00000` and `nand write ... <filesize>`, then reboots automatically.
4. **Never do any of these**:
   - Do **not** upload `sysupgrade.bin` (wrong branch / corrupts partition);
   - Do **not** upload raw MTD partition dumps or any file **larger than 50 MB** (the U-Boot upload RAM buffer sits only ~**82 MiB** away from U-Boot's own executable code — oversized uploads overwrite U-Boot and brick the board);
   - Do **not** click any `U-Boot update` or `ART update` buttons on the page;
   - Do **not** unplug power, press Reset, or disconnect the cable during write.
5. **Wait full 4 minutes** after clicking upload. The browser progress stalling or showing "site can't be reached" is expected once U-Boot finishes writing and reboots. New OpenWrt's first boot takes extra time. Do not panic-reflash.
6. **Untouched partitions**: Never reflash U-Boot, MIBIB, `BOOTCONFIG`, `mtd10` env, or ART. Legacy rollback images are kept strictly in private local backups and never uploaded to this public repository.

---

## 5. First Boot & Secure Defaults

- **Out-of-the-box secure defaults**:
  - **Wi-Fi radio is disabled by default** (`radio0.disabled='1'`, iface `disabled='1'`, `encryption='none'`) — no open unencrypted SSID is ever broadcast.
  - **root password is initially empty** (Dropbear password auth enabled on LAN). **Connect via wired LAN and set a strong root password immediately.**
  - LAN IP `192.168.1.1/24`; use any `lan1`/`lan2`/`lan3` port — do not plug your LAN PC into `wan`.
- **Recommended post-flash setup (wired connection)**:
  1. Open `http://192.168.1.1`, log in as `root` with empty password.
  2. **System → Administration (系统 → 管理权)** — set root password and click Save & Apply (保存并应用).
  3. **Network → Interfaces (网络 → 接口)** — edit `WAN`, set protocol `PPPoE`, enter ISP credentials (copy-paste recommended), keep IPv6 automatic, Save & Apply.
  4. **Network → Wireless (网络 → 无线)** — edit `762_2.4G`, tab **Wireless Security (无线安全)**: encryption `WPA2-PSK/WPA3-SAE Mixed Mode`, enter Wi-Fi key, `802.11w` set to **Optional (可选)**. Save & Apply, then click **Enable (启用)** on the radio row in the wireless list to turn RF on.
  5. For fixed LAN IPs, go to **Network → DHCP (网络 → DHCP) → Leases (租约)** to add static leases.
- **Static lease pitfalls**:
  - In `dnsmasq`, **do not put both Ethernet and Wi-Fi MACs of one laptop into a single `host` entry with one IP** — matching can fail and hand out a dynamic pool IP instead. Create **one independent `host` entry per MAC**, each with a non-conflicting IP.
  - Phones with Private Wi-Fi Address / randomized MAC enabled appear with that random MAC to DHCP; static leases must match the MAC currently used on Wi-Fi.

---

## 6. Daily Usage, Extensions & Maintenance

- **"Stability over chasing snapshots" for OS & packages**:
  - This is a pinned OpenWrt `SNAPSHOT` baseline, while upstream package feeds rebuild daily. **Do not click "Upgrade All" in LuCI's package manager.** Mixing rolling-rebuilt packages into a pinned system can break dependencies. A router that runs stably needs no package upgrades; for a newer OS, build a fresh image and upgrade with `sysupgrade.bin`.
  - Install only individual user-space packages when needed. For kernel modules (`kmod-*`), **only install ones built for this exact kernel `.vermagic` hash**.
- **Signed kmod feed (all 47 built-in modules are already included — usually you never need this)**:
  - Put `https://sunset1014.github.io/openwrt-rax3000qy-custom/kmods/packages.adb` into `/etc/apk/repositories.d/customfeeds.list`.
  - If GitHub Pages fails over IPv6 with TLS/I/O errors, pin an official IPv4 in `/etc/hosts` (see section 3.8), then run `apk update` (never use `--allow-untrusted`).
- **NAT1 (Full Cone NAT) addon & switch** (once installed from `nat1-addon-r15-a1` or built from branch `feat/nat1-addon-build`):
  - **Web UI (recommended)**: LuCI menu **Network → NAT1 Switch (网络 → NAT1 开关)** — click **开启 NAT1** to enable or **关闭 NAT1** to disable. Takes effect immediately. Built by `.github/workflows/build-nat1-addon.yml` on branch `feat/nat1-addon-build`, published to Release `nat1-addon-r15-a1`.
  - **SSH CLI**: `nat1-switch on` / `nat1-switch off` / `nat1-switch status`.
  - **Upgrade note**: The NAT1 kernel module is bound to this kernel's `.vermagic` hash. After a future `sysupgrade.bin` firmware upgrade with a different kernel, rebuild the matching module for the new kernel (it remains valid as long as you don't change the firmware).
- **Inbound exposure & remote administration**: Inbound WAN traffic is blocked by default and there is no port forwarding or UPnP preinstalled. Any device on LAN/Wi-Fi can manage the router via `http://192.168.1.1`. Do not expose LuCI directly to the public Internet. Managing the router from any phone/tablet/laptop at home works out of the box; remote access from outside the home Internet connection intentionally requires a separate secure tunnel setup.
- **Included diagnostics**: `iperf3` and `ethtool` are preinstalled (zero background overhead when idle). Check link speed with `ethtool lanX`:
  - `Speed: 1000Mb/s, Duplex: Full` = gigabit link;
  - If the port advertises gigabit but negotiates only `100Mb/s`, inspect the cable (4-wire/poor crimp) or check whether the peer device itself (e.g., many TVs/set-top boxes) has only a 100M NIC.
- **Understanding memory readouts**: After heavy throughput tests, `MemAvailable` may read 20–30 MB while `/proc/meminfo` shows `AnonPages` and `Committed_AS` of only a few MB. The difference is the kernel's reusable Wi-Fi DMA `page_pool` buffer cache, **not a memory leak**. Never run scheduled `drop_caches` scripts — they force the Wi-Fi driver to reallocate buffers and hurt throughput.

---

## 7. Real-Hardware Stress Test & Benchmarks

Verified on physical hardware:

- **~19-minute full-load bidirectional Wi-Fi stress test** (`iperf3 --bidir` between laptop and router over LAN):
  - SoC and Wi-Fi RF temperatures rose from **51°C** to a steady peak of **56°C** (ΔT ≈ 38°C over ~18°C ambient);
  - `ath11k_thermal` `cur_state` stayed at **0 throughout** (zero radio throttling), CPU stayed locked at **1008 MHz** on both cores;
  - Zero `thermal-guard` trigger logs, zero `ath11k` driver asserts/crashes, zero OOM kills, zero kernel panics/call traces.
- **CPU headroom**: Average total CPU usage ~36.6% during bidirectional load, with softirq (`sirq`) averaging ~23.8% — over 60% CPU headroom remained.
- **Throughput reference** (20 MHz `HE20`, dense neighboring RF environment — varies by environment):
  - Uplink (client → router): stable 134–169 Mbps (~149 Mbps average);
  - Single-direction downlink baseline: ~154–166 Mbps;
  - Combined bidirectional throughput: ~177–212 Mbps on normal full segments with no thermal decay.
- **Reconnect resilience**: Disconnecting the client's Wi-Fi for ~30 s mid-test recovered automatically to full link rate (286.7 Mbps, PMF `MFP: yes`) with working Internet forwarding.
- **Flash health**: UBI reports `0` bad PEBs, very low erase counters (single digits), and large free `/overlay` space.
- **Ports & public IP**: WAN and LAN1/LAN3 negotiate full gigabit. PPPoE obtained a real ISP public IPv4 (not `100.64.x.x` CGNAT, matching external IP lookups) and a public IPv6 `/60` prefix delegation working with SLAAC/DHCPv6.
  - Note: Dynamic public IPs from residential ISPs (e.g., China Telecom) change on PPPoE redial — this is normal, and the reassigned address remains public.

---

## 8. Known Benign Kernel / System Log Messages

All of the following were verified to be harmless on this board — no action needed:

| Log message | Explanation | Action |
|---|---|---|
| `psci: [Firmware Bug]: failed to set PC mode: -1` | Stock SBL does not implement the requested PSCI power-collapse mode call; common upstream IPQ5018 notice | None |
| `ubi: mtd15 is already attached to ubi0` / `UBI error: cannot attach mtd15` | Both U-Boot `bootargs` and DT `bootargs-append` pass `ubi.mtd=rootfs`; second duplicate attach is skipped. First attach and `root=/dev/ubiblock0_1` mount work normally | None (not worth changing boot params) |
| `check access for rdinit=/init failed: -2, ignoring` | Standard OpenWrt early init check | None |
| `gpio_button_hotplug: loading out-of-tree module taints kernel` | Standard OpenWrt out-of-tree button module flag | None |
| `qcom_snand ... Warning: due to hw limitation, the reported number of the corrected bits may be inaccurate` | QPIC controller driver notice on Dosilicon NAND | None |
| `overlayfs: null uuid detected in lower fs...` | squashfs lower layer lacks UUID; overlayfs falls back safely | None |
| `odhcpd: No default route present, setting ra_lifetime to 0` / `rfc9096: br-lan: piofile updated` | RFC 9096 prefix-deprecation procedure while WAN renegotiates a new IPv6 PD prefix | None (old `deprecated` IPv6 expires automatically) |
| `dnsmasq: possible DNS-rebind attack detected: ...` | `rebind_protection` blocked a DNS answer pointing to a private IP (working as intended); occasional NTP pool domain | None (main NTP time source works fine) |
| `/etc/rc.d/S19wpad` symlink exists without `wpad` process | `hostapd-common` ships a generic init wrapper; exits immediately because `wpad` binary isn't installed (zero RAM overhead) | None |

---

## 9. Repository Layout & Automated Builds

```
.github/workflows/
  build.yml            # Main manual firmware build workflow (prepare_only precheck, full build, Release & signed feed)
  publish-kmods.yml    # Publishes signed kmod repo to gh-pages only (strict identity gates with target Release)
patches/               # Board DTS/kernel/image patches (0001 DTS/2.4G/ECC/cal, 0002 packages, 0003 sysupgrade, 0004 cal fallback, 0005 JFFS2 off)
target-overlay/        # Board-specific files overlaid onto OpenWrt source tree
package/
  ipq-wifi-cmcc_rax3000q/   # Custom BDF package (install-overlay delivery)
  luci-theme-maofan/        # Vendored maofan pure theme
files/                 # Rootfs overlay (one-shot MAC derivation & secure defaults, thermal-guard, sysctl tuning)
configs/seed.config    # Minimal seed configuration
scripts/
  prepare-source.sh    # Pin source & feeds, apply patches, seed .config, run strict config checks
  prepare-checks.sh    # Precheck: toolchain/kernel dtb/patch 0960/hostapd SAE build & semantic checks (no firmware images)
  verify-rootfs.sh     # Strict post-build rootfs verification
  verify_config.py / verify_dtb.py / verify_bdf.py / verify_luci_sources.py
  publish-pages.sh     # Signed packages.adb index & gh-pages publishing (with key-fingerprint identity gates)
```

- **Triggering**: `build.yml` and `publish-kmods.yml` run only via manual `workflow_dispatch`. Run a `prepare_only=true` precheck first (compiles and verifies without producing firmware images), then `prepare_only=false` for a formal release build.
- **Branch note**: The standalone NAT1 addon build workflow (`build-nat1-addon.yml`) is maintained on branch **`feat/nat1-addon-build`**. It builds only the signed addon packages and publishes the standalone Release `nat1-addon-r15-a1`, without altering default firmware builds on `main`.

---

## 10. Privacy & Security Boundaries

- This public repository, GitHub Releases, `gh-pages`, and the firmware itself **never contain**:
  - PPPoE credentials, Wi-Fi passwords, or user-set root passwords;
  - Real user device MAC addresses, full derived MAC addresses, public IP addresses, or any raw MTD dumps.
- The firmware ships with zero personal credentials or personal static leases baked in. All passwords and ISP credentials are set locally by the user after first flash over LAN.
- Rollback images of previous firmware and private configuration backups are personal private files and are never uploaded to this project's public channels.

---

*License & Credits: Based on [OpenWrt](https://github.com/openwrt/openwrt) (GPLv2 / various OSS licenses) and its `packages` / `luci` feeds; Maofan theme (Apache-2.0); BDF & netfilter `nft-fullcone` community works under their respective licenses. See individual subdirectories for licenses.*
