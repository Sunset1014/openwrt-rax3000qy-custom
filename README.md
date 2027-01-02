# CMCC RAX3000QY 定制 OpenWrt（纯 2.4G / 低内存余量 / 官方 host 网络栈）

针对二手中国移动 CMCC RAX3000Q / RAX3000QY（IPQ5018 / 256MiB RAM / Dosilicon DS35M1GA 或 GigaDevice SPI-NAND）定制的极简、低内存占用、高稳定 2.4 GHz 主路由固件。

## 基线与路线

- **基线**：纯官方 `openwrt/openwrt` `main`，锁定 commit `dc90bac4ce4525d56c87a16a49ea81c9a59a40aa`（`r39987-dc90bac4ce`，Linux `6.18.71`）。
- **Feed**：仅 `packages`（`239931a05db436c129b508d421ab9aa385953b01`）与 `luci`（`9e20a76d20622946096bccacbe4557ddcc2adcd2`），最小化依赖面。
- **不采用 NSS 驱动栈**：使用官方上游 `stmmac`（`DWMAC_IPQ5018`）+ `qca8k` DSA 交换驱动 + 官方 host `ath11k`（`kmod-ath11k-ahb`）。无 NSS 队列/内存池/ECM D 状态占用，保留软件流卸载 `flow_offloading='1'`（`flow_offloading_hw='0'`）。
- **CPU 频率**：官方补丁 `0912` 移除了会导致 IPQ5018 卡顿的 800MHz OPP，CPU 固定跑额定满血 1008MHz（不超频、不降频）。

## 2.4G-only 设计要点

- DTS 不引入 `ipq5018-qcn6122.dtsi`（无 `wifi1`/`wifi2` QCN6122 节点），`pcie1` 显式 `disabled`，`q6_region` 保持单 PD **27 MiB**，`tz_region` 扩为 **4 MiB**（结束地址 `0x4b000000`，恰好不碰 Q6 区）。
- `q6v5_wcss` 使用单 PD 固件对 `q6_fw.mdt` + `m3_fw.mdt`（`ath11k-firmware-ipq5018`），`&wifi` `status="okay"`、`fw-memory-mode=2`、`ieee80211-freq-limit=<2400000 2483000>`，不设置旧多 PD 的 `qcom,bdf-addr`。
- BDF：本仓库 `package/ipq-wifi-cmcc_rax3000q` 打包原版 2.4G BDF payload（131072 字节，SHA-256 `3535a9dc59285255c543b6bc729a4ee5c4cf38413a35d780a8f9021123acc356`），以 5 个规范外层 IE 提供多个 board-name 索引，并采用官方 `ipq-wifi` 同款 `install-overlay` 机制（文件先放入包内 `/rootfs-overlay` 路径，避免 `apk` 报两个包占有同一 `board-2.bin` 路径的归属冲突；待所有包解压完后由 `default_postinst` 将 overlay 覆盖到目标 rootfs 并删除临时目录），从而用定制 BDF 替换 `ath11k-firmware-ipq5018` 的通用 `board-2.bin`。
- 校准数据：主路径使用 DTS nvmem `calibration` 单元直接读取 `0:art` `0x1000` 原始 128KiB（内核原样下发，**不修改 MAC**）；`11-ath11k-caldata` 兜底同样只做 `caldata_extract "0:art" 0x1000 0x20000`，绝不调用 `ath11k_patch_mac`（避免覆盖 RF 参数表导致 Q6 `phyrf_reset.c` 断言 / WMI ready `-110`）。
- 闪存：合入 Dosilicon 驱动（补丁 `0960`，基于 Linux 6.18.71 实际 `spinand` 列表重生成上下文，颗粒 `0xE5`/`0x21` `DS35M1GA`），DTS 固定 `nand-ecc-step-size=512`、`nand-ecc-strength=4`（适配 64B OOB + QPIC 主机 ECC4），内核配置仅额外关闭 `JFFS2_FS`。
- 启动与升级：`bootargs-append` 为 `root=/dev/ubiblock0_1 ubi.mtd=rootfs swiotlb=1 coherent_pool=2M`。`sysupgrade` 走独立的 `cmcc,rax3000q` 分支：`CI_UBIPART="rootfs"` + `nand_do_upgrade`，只写 `rootfs` UBI 分区内的卷，不写 `mtd10` env、不动 U-Boot/MIBIB/BOOTCONFIG/ART。

## 软件与功能取舍（极简原则）

- **网络**：主路由 PPPoE（`ppp`/`ppp-mod-pppoe`）、LAN `192.168.1.1`、IPv6 保留（`odhcp6c` + `odhcpd-ipv6only`，干净 SLAAC）、1 WAN + 3 LAN 普通桥接。
- **DNS/DHCP**：官方干净 `dnsmasq`（非 full、无 SmartDNS、无 `dns_redirect` 劫持、缓存默认）。
- **内存**：`zram-swap`（默认 lzo 压缩交换，自动容量约 `MemTotal/2` MB，按需分配，平时不占物理内存），`sysctl` 仅加 `vm.percpu_pagelist_high_fraction=100`（保留官方 `min_free_kbytes` 安全水位）。
- **无后台花活**：不装 AdGuard、代理插件、组网、UPnP、nlbwmon、watchcat、autoreboot、DDNS、SQM、实时流量统计守护等。
- **hostapd**：`hostapd-basic-mbedtls`（不带 `wpa_supplicant` 守护进程，纯上游未魔改）。经编译实证：OpenWrt 的 `DRIVER_MAKEOPTS` 命令行向 hostapd 传入 `CONFIG_SAE=y` 与 `CONFIG_TLS=mbedtls`（gcc 编译行带 `-DCONFIG_SAE`、`-DCONFIG_TLS_MBEDTLS`，编译 `sae.o`），而当前锁定的 hostap（`2026-12-03`）已将 PMF（`ieee80211w`）配置解析无条件编译内建，因此原生支持 `sae-mixed` + `ieee80211w='1'`。预检直接核验真实 gcc `-D` 宏、`sae.o`、`.pkgdir` 安装文件和 `readelf` mbedtls 依赖；正式固件 rootfs 验收再次检查 `hostapd` 二进制并确认无 `wpa_supplicant`/`wpad`。
- **界面**：LuCI 纯现代 ucode/JS（无 `luci-lua-runtime`）+ 简体中文（`zh-cn`），默认主题为 **maofan 纯主题 1.3.6**（固定上游 commit `40b6e5eb65d7a374562ecd3a6098d72fe1acdc88` vendor 到 `package/luci-theme-maofan/`，只修登录跳转/删除无仪表盘时无用的设置按钮/本地渐变壁纸零联网），保留 `luci-theme-bootstrap` 后备与官方软件包管理页 `luci-app-package-manager`（适配 `apk`）。
- **轻量温控守护**：`thermal-guard`（`ash` + `procd`，默认 30s 间隔，平时 `cur_state=0` 满血零干预）。当 SoC tsens 或 2.4G `ath11k_hwmon` 超过阈值时，才按阶梯设置 `ath11k_thermal` cooling device 的 `cur_state`（发射占空比关闭百分比，0=不限制），带 5°C 回差自动恢复，停止服务自动复位为 0。阈值写在 `/etc/config/thermal_guard`，可用 UCI 直接调整。
- **固定本地单播 MAC**：首次启动由 `0:art` 校准数据哈希派生 `02:xx:xx:xx:xx:xx` 形式的稳定 MAC（LAN=`base`，WAN=`base+1`，2.4G=`base+2`），写入常规 UCI（刷后也可在 LuCI 修改，脚本只运行一次后自删除）。

## 公开构建安全边界

- 仓库、Release、gh-pages 中**绝不包含** PPPoE 账号密码、Wi-Fi 密码、root 密码、个人专属 MAC 或任何 MTD 备份。
- 镜像默认无线 `disabled '1'` 且 `encryption 'none'`（射频未开启前不会广播开放 SSID），WAN 防火墙默认拒绝外部入站。
- root 密码、PPPoE 账密、Wi-Fi 密码（刷后 `sae-mixed` + `ieee80211w=1`）均只在刷机后通过有线 LAN 本地 SSH 写入。
- apk kmod 仓库签名密钥对保存在 GitHub Actions Cache（固定缓存键跨构建复用），**不进入 git 仓库**；公钥随 `base-files` 写入固件 `/etc/apk/keys/`，kmod 索引 `packages.adb` 由 `private-key.pem` 签名并发布到 `gh-pages` 分支 `/kmods/`。

## 工作流用法（只允许手动触发）

在 GitHub Actions 页面手动运行 `Build OpenWrt (CMCC RAX3000QY 2.4G-only)`：

1. **预检（不产固件）**：`prepare_only = true`（建议同时 `make_release = false`、`publish_pages = false`）。
   - 执行 `prepare-source.sh`（补丁、包、feeds SHA 核对、`defconfig`、`verify_config.py` 严格检查必需/禁止包与 LuCI i18n 包）。
   - 执行 `prepare-checks.sh`：先编宿主机工具（`tools/compile`）与交叉工具链（`toolchain/compile`），再准备内核（含全部补丁 `0960`）、生成最终内核 `.config` 并编译内核 dtb；随后做内核 `.config` 符号检查、Dosilicon 驱动 `dosilicon.o` 单文件编译、按官方 `Image/BuildDTB` 参数编译板级 DTB 并做语义属性核验、LuCI 视图/模板/ACL/中文源核验；再执行 `target/linux/compile` 编译内核 Image/模块生成 `Module.symvers`（供 kmod modpost 链接用），最后试编 BDF 包、maofan 包、`luci-base`、`hostapd`（验证 `.apk` 产出与 `CONFIG_SAE=y`）。**全程绝不执行固件 `make`、`target/linux/install` 或 `target/install`，不生成任何固件镜像（`factory.ubi`/`sysupgrade.bin`）。**
   - 上传 `prepare-only-report-*` Artifact 后结束，**绝不执行固件 `make`**。
2. **正式编译**：经用户逐项确认功能取舍清单后，设 `prepare_only = false`，按需选择 `make_release` / `publish_pages` / `extra_packages`。
   - 编译完成后先跑 `scripts/verify-rootfs.sh` 检查 rootfs 内容（BDF SHA、无 5G/PCIe/USB 模块、无 wpad、LuCI 页面齐全、无预置密钥、factory.ubi `UBI#` 头与大小）。
   - 上传固件 Artifact，并按输入创建 Release（`factory.ubi`、`sysupgrade.bin`、`SHA256SUMS`、manifest、`config.buildinfo` 等）和发布 gh-pages 签名 kmod 源。

## 刷机红线提醒

- **首次刷机**：断电按住 Reset 约 10 秒进 U-Boot 网页（`192.168.1.1`），**只上传 `*-factory.ubi`**。
- **严禁**用网页刷 raw `mtd15` 全分区备份（110MiB 会覆盖 U-Boot 自身 RAM 代码导致变砖）；**严禁**点击网页的 `U-Boot update` 或 `ART update` 按钮。
- **回滚旧系统**：使用本地私有备份目录中制作的回滚 `factory.ubi`（只含原卷表、`kernel` 与 `rootfs` 原始 PEB，约 24.38MiB），**回滚包属于个人私有文件，不上传本公开仓库**。
