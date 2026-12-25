include $(TOPDIR)/rules.mk

PKG_NAME:=smartdns
PKG_SOURCE_DATE:=2026-12-25
PKG_UPSTREAM_VERSION:=Release48.5-RC1
SMARTDNS_VERSION:=$(subst -RC,_rc,$(patsubst Release%,%,$(PKG_UPSTREAM_VERSION)))
PKG_VERSION:=$(subst -,.,$(PKG_SOURCE_DATE)).$(SMARTDNS_VERSION)
PKG_RELEASE:=1
PKG_SOURCE_VERSION:=9d9d8db3daf801a841897bf14f0cea0c75a2a9a6

PKG_SOURCE_PROTO:=git
PKG_SOURCE:=$(PKG_NAME)-$(PKG_SOURCE_DATE)-$(PKG_UPSTREAM_VERSION).tar.gz
PKG_SOURCE_URL:=https://github.com/pymumu/smartdns.git
PKG_SOURCE_SUBDIR:=$(PKG_NAME)-$(PKG_SOURCE_DATE)-$(PKG_UPSTREAM_VERSION)
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)/$(BUILD_VARIANT)/$(PKG_NAME)-$(PKG_SOURCE_DATE)-$(PKG_UPSTREAM_VERSION)
PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk
MAKE_VARS += VER=$(PKG_UPSTREAM_VERSION)\@$(PKG_SOURCE_DATE)
MAKE_PATH:=src

define Package/smartdns
	SECTION:=net
	CATEGORY:=Network
	TITLE:=A local DNS server to obtain the fastest access results
	URL:=http://github.com/pymumu/smartdns/
	MAINTAINER:=honwen <https://github.com/honwen>
	DEPENDS:=+ca-bundle +libpthread +libopenssl +libatomic +zlib
endef

define Package/smartdns/description
SmartDNS accepts DNS query requests from local clients,
obtains DNS query results from multiple upstream DNS servers,
and returns the fastest access results to clients.
endef

define Package/smartdns/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/src/smartdns $(1)/usr/bin/smartdns
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/smartdns.init $(1)/etc/init.d/smartdns
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_DATA) ./files/smartdns.config $(1)/etc/config/smartdns
endef

$(eval $(call BuildPackage,smartdns))
