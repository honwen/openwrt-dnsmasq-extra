# Usage

- `OpenWrt(<=21)` use [branch:openwrt_v21](https://github.com/honwen/openwrt-dnsmasq-extra/tree/openwrt_v21)

- 从 `OpenWrt(>=24.10)` 的 [SDK][s] 编译

  ```bash
  # 以 ar71xx 平台为例
  tar xjf OpenWrt-SDK-ar71xx-for-linux-x86_64-gcc-4.8-linaro_uClibc-0.9.33.2.tar.bz2
  cd OpenWrt-SDK-ar71xx-*
  # 添加 feeds
  git clone https://github.com/shadowsocks/openwrt-feeds.git package/feeds
  # 获取 Makefile
  git clone https://github.com/chenhw2/openwrt-dnsmasq-extra.git package/feeds/openwrt-dnsmasq-extra
  # 选择要编译的包 Network -> [aiodns, smartdns, dnsproxy, dcompass, dnsmasq-extra]
  make menuconfig
  # 开始编译
  make package/feeds/openwrt-dnsmasq-extra/aiodns/compile V=99
  make package/feeds/openwrt-dnsmasq-extra/dnsproxy/compile V=99
  make package/feeds/openwrt-dnsmasq-extra/dcompass/compile V=99
  make package/feeds/openwrt-dnsmasq-extra/smartdns/compile V=99
  make package/feeds/openwrt-dnsmasq-extra/dnsmasq-extra/compile V=99
  ```

## 版本维护

APK 和 opkg 共用 `PKG_VERSION-rPKG_RELEASE`。Makefile 从上游信息生成
`PKG_VERSION`，`PKG_RELEASE` 展开后为非负整数。

- `PKG_UPSTREAM_VERSION` 保存发布版本或标签，例如 `v2026.1002`、`Release48.5-RC1`。
- `PKG_SOURCE_VERSION` 保存 Git 提交或下载文件名中的短提交号。
- `PKG_SOURCE_DATE` 保存源码或数据日期。重新生成 dnsmasq-extra 数据时只更新这个日期字段。
- `./update.sh` 检查更新，`./update.sh --update` 写入上游信息。手动打包同一版本的新修订时递增 `PKG_RELEASE`。

从旧版 opkg 迁移时，`aiodns` 和已归档的 `ChinaDNS` 的新版本号排序低于旧格式。
如果设备已安装其中任一旧包，首次迁移时需手动替换相应包。新刷固件不受影响。

# Recommend

- dnsmasq-extra + aiodns **_(recommended)_**

- dnsmasq-extra + smartdns **_(recommended)_**

- dnsmasq-extra + dcompass _(experimental)_

- dnsmasq-extra + dnsproxy

- dnsmasq-extra + ss(r)-tunnel (+dnsFtcp)

# Clean DNS Upstream

- aiodns@7100 with multidns/DoT/DoH/DNSCrypt

- dnsproxy@7200 with multidns/DoT/DoH/DNSCrypt

- dcompass@7500 with multidns/DoT/DoH

- smartdns@7700 with multidns/DoT/DoH

- dnsmasq-extra
  - dnsmasq for adblock/bogus
  - dnsmasq/ipset for aiodns/dnsproxy/smartdns/dcompass/ss(r)-tunnel

[s]: https://wiki.openwrt.org/doc/howto/obtain.firmware.sdk
