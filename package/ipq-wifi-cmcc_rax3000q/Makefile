include $(TOPDIR)/rules.mk

PKG_NAME:=ipq-wifi-cmcc_rax3000q
PKG_RELEASE:=1
PKG_FLAGS:=nonshared

include $(INCLUDE_DIR)/package.mk

define Package/ipq-wifi-cmcc_rax3000q
  SECTION:=firmware
  CATEGORY:=Firmware
  TITLE:=Board data (BDF) for CMCC RAX3000Q/QY 2.4 GHz (IPQ5018)
  DEPENDS:=+ath11k-firmware-ipq5018
endef

define Package/ipq-wifi-cmcc_rax3000q/description
 Device specific, unmodified 2.4 GHz BDF for CMCC RAX3000Q / RAX3000QY,
 published under several board names so mainline ath11k finds it regardless
 of whether the Q6 firmware reports board-id 36 or 255.
endef

define Build/Compile
endef

define Package/ipq-wifi-cmcc_rax3000q/install
	$(INSTALL_DIR) $(1)/lib/firmware/ath11k/IPQ5018/hw1.0
	$(INSTALL_DATA) ./files/board-2.bin $(1)/lib/firmware/ath11k/IPQ5018/hw1.0/board-2.bin
endef

$(eval $(call BuildPackage,ipq-wifi-cmcc_rax3000q))
