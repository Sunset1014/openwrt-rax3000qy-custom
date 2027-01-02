# SPDX-License-Identifier: GPL-2.0-only
# Standalone nft_fullcone kernel module for RAX3000Q build-r15-a1 (kernel 6.18.71).
include $(TOPDIR)/rules.mk

PKG_NAME:=nft-fullcone
PKG_RELEASE:=101

PKG_SOURCE_PROTO:=git
PKG_SOURCE_DATE:=2023-05-17
PKG_SOURCE_URL:=https://github.com/fullcone-nat-nftables/nft-fullcone.git
PKG_SOURCE_VERSION:=07d93b626ce5ea885cd16f9ab07fac3213c355d9
PKG_MIRROR_HASH:=skip

PKG_LICENSE:=GPL-2.0

include $(INCLUDE_DIR)/kernel.mk
include $(INCLUDE_DIR)/package.mk

define KernelPackage/nft-fullcone
  SUBMENU:=Netfilter Extensions
  DEPENDS:=+kmod-nft-nat
  TITLE:=Netfilter nf_tables fullcone NAT support (NAT1)
  FILES:=$(PKG_BUILD_DIR)/src/nft_fullcone.ko
  AUTOLOAD:=$(call AutoProbe,nft_fullcone)
endef

define KernelPackage/nft-fullcone/Description
  nftables fullcone expression kernel module for Full Cone NAT (NAT1).
endef

define Build/Compile
	+$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)/src" KCFLAGS="-Wno-error" modules
endef

$(eval $(call KernelPackage,nft-fullcone))
