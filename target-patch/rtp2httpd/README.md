# rtp2httpd packages (vendored)

OpenONU/AN758x 用的是官方 OpenWrt feeds，官方 feeds 没有 `rtp2httpd` 和
`luci-app-rtp2httpd`（见其 `scripts/patch-feeds.py` 里的说明）。这里原样放入
ImmortalWrt feeds 里的两个包，随 PON 构建一起编译：

- `rtp2httpd/` ← `immortalwrt/packages @ 1b1c520da8b5249c6c902e42bf6685c21c5e4d55`
  （`net/rtp2httpd`，PKG_VERSION 3.17.2）
- `luci-app-rtp2httpd/` ← `immortalwrt/luci @ 5ee584a3bab1e8766c1adc9e0aae260ee766584d`
  （`applications/luci-app-rtp2httpd`）

`Scripts/Packages.sh` 会把这两个目录拷到源码树的 `package/` 里，并把
`luci-app-rtp2httpd/Makefile` 里的 `include ../../luci.mk` 改成
`include $(TOPDIR)/feeds/luci/luci.mk`（原 Makefile 假定自己在 feeds/luci 下）。

组播设置由 `Scripts/Inject-ITV.sh` + `target-patch/itv/` 负责。默认不再创建
`pon0.30` → `br-iptv` 的 IPTV 二层桥（旧的 97-pon-net 已删除）；需要时手动建
`itv` 接口，组播路由 / IGMPv2 由 hotplug 自动补齐。
