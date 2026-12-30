#!/bin/bash
# SPDX-License-Identifier: MIT
# ImmortalWrt unified build — per-config settings / source-tree injection.
#
# Called with CWD = the cloned source tree root ($GITHUB_WORKSPACE/wrt).
# Receives WRT_CONFIG / WRT_TARGET via env.

# OpenONU/AN758x（PON 光猫）：上游 configs/ 存在即视为该树。只保留 IP / 主题 /
# 自定义包和 rtp2httpd IPTV 定制，其余配置与注入一律遵循上游。
AN758X=0
[[ "${WRT_CONFIG^^}" == PON-* ]] && [ -f ./configs/common.config ] && AN758X=1
if [ "$AN758X" = 1 ]; then echo "OpenONU/AN758x 树：做 IP / 主题 / rtp2httpd IPTV 定制"; fi

# OpenONU/OpenONU 的 BCM685xx（TEWA-1108V / Linux 7.4 / apk）：与 AN758x 一样以上游
# configs/ 为准，不改 apk 源、不注入 DHCP 池 / IPv6 relay / IPTV，避免偏离上游。
OPENONU_BCM=0
[[ "${WRT_CONFIG^^}" == OPENONU-BCM* ]] && [ -f ./configs/bcm685xx.config ] && OPENONU_BCM=1
if [ "$OPENONU_BCM" = 1 ]; then echo "OpenONU/OpenONU BCM685xx 树：保留上游 OpenONU 配置与 apk 源"; fi

# ---- default theme + IP + hostname + timezone ----
sed -i "/attendedsysupgrade/d" $(find ./feeds/luci/collections/ -type f -name "Makefile" 2>/dev/null) 2>/dev/null
sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" $(find ./feeds/luci/collections/ -type f -name "Makefile" 2>/dev/null) 2>/dev/null
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $(find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" 2>/dev/null) 2>/dev/null

WIFI_SH=$(find ./target/linux/{mediatek/filogic,qualcommax}/base-files/etc/uci-defaults/ -type f -name "*set-wireless.sh" 2>/dev/null)
WIFI_UC="./package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
if [ -n "$WIFI_SH" ] && [ -f "$WIFI_SH" ]; then
	sed -i "s/BASE_SSID='.*'/BASE_SSID='$WRT_SSID'/g" $WIFI_SH
	sed -i "s/BASE_WORD='.*'/BASE_WORD='$WRT_WORD'/g" $WIFI_SH
elif [ -f "$WIFI_UC" ]; then
	sed -i "s/ssid='.*'/ssid='$WRT_SSID'/g" $WIFI_UC
	sed -i "s/key='.*'/key='$WRT_WORD'/g" $WIFI_UC
	sed -i "s/country='.*'/country='CN'/g" $WIFI_UC
	sed -i "s/encryption='.*'/encryption='psk2+ccmp'/g" $WIFI_UC
fi

CFG_FILE="./package/base-files/files/bin/config_generate"
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE
sed -i "s/timezone='GMT0'/timezone='CST-8'/g" $CFG_FILE
sed -i "s/zonename='UTC'/zonename='Asia\\/Shanghai'/g" $CFG_FILE
echo "default timezone set to Asia/Shanghai (CST-8)!"

# default root password = "password" (md5crypt)
# 只替换 root 那一行，别整文件覆盖：base-files 的 /etc/shadow 里还有
# daemon / network / nobody 的锁定条目（`*`），用 `>` 重写会把它们全删掉。
SHADOW=./package/base-files/files/etc/shadow
{
	echo 'root:$1$4C5K7.$KQSzgarR6TWvov9ZTlKPS0:0:0:99999:7:::'
	grep -v '^root:' "$SHADOW" 2>/dev/null || true
} > "$SHADOW.new" && mv "$SHADOW.new" "$SHADOW"
echo "default root password set to 'password'!"

# ---- luci / theme / language appended to .config ----
echo "CONFIG_PACKAGE_luci=y" >> ./.config
echo "CONFIG_LUCI_LANG_zh_Hans=y" >> ./.config
echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> ./.config
if [ "$WRT_THEME" = "maofan" ]; then
	echo "CONFIG_PACKAGE_luci-app-maofan=y" >> ./.config
	echo "CONFIG_PACKAGE_maofan-data=y" >> ./.config
	echo "CONFIG_PACKAGE_maofan-stun=y" >> ./.config
fi
# 上游 common.config 会选 luci-theme-openonu；不用它时在 defconfig 前关掉，
# 别让这个纯冗余主题继续编进镜像。
if [ "$AN758X" = 1 ] && [ "$WRT_THEME" != "openonu" ]; then
	sed -i 's/^CONFIG_PACKAGE_luci-theme-openonu=y$/# CONFIG_PACKAGE_luci-theme-openonu is not set/' ./.config
fi
# 上游 common.config 默认选 luci-app-iptv + omcproxy；PON 不用它，换成 rtp2httpd。
if [ "$AN758X" = 1 ]; then
	for sym in luci-app-iptv luci-i18n-iptv-zh-cn omcproxy; do
		sed -i "s/^CONFIG_PACKAGE_${sym}=y$/# CONFIG_PACKAGE_${sym} is not set/" ./.config
	done
	cat >> ./.config <<'EOF'
CONFIG_PACKAGE_rtp2httpd=y
CONFIG_PACKAGE_luci-app-rtp2httpd=y
CONFIG_PACKAGE_luci-i18n-rtp2httpd-zh-cn=y
EOF
fi
# 上游默认带的服务/接口这里都不要：硬盘休眠、网络共享、WireGuard / Tailscale
# 的默认接口（wg / tailscale0）。kmod-wireguard 留着但去掉 sessions/proto 不会出场。
if [ "$AN758X" = 1 ]; then
	for sym in luci-app-hd-idle luci-i18n-hd-idle-zh-cn hd-idle \
	           luci-app-samba4 luci-i18n-samba4-zh-cn samba4-server \
	           luci-proto-wireguard wireguard-tools tailscale; do
		sed -i "s/^CONFIG_PACKAGE_${sym}=y$/# CONFIG_PACKAGE_${sym} is not set/" ./.config
	done
fi

# ---- apk feed = official (snapshots) ----
# dependency chain: IMAGEOPT -> VERSIONOPT -> VERSION_REPO (all three required,
# otherwise kconfig silently drops the repo and the source never takes effect).
# AN758x 保持上游自己的 VERSION_DIST / VERSION_REPO（OpenONU），不指向 immortalwrt 源。
if [ "$AN758X" != 1 ] && [ "$OPENONU_BCM" != 1 ]; then
echo 'CONFIG_IMAGEOPT=y' >> ./.config
echo 'CONFIG_VERSIONOPT=y' >> ./.config
echo 'CONFIG_VERSION_REPO="https://downloads.immortalwrt.org/snapshots"' >> ./.config
fi

# ---- manual package tweaks ----
if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

# ---- base-files uci-defaults (shared dir for the snippets below) ----
UDIR="./package/base-files/files/etc/uci-defaults"
mkdir -p "$UDIR"

# iStore 的 taskd 日志目录修复已随 iStore 一起删除；这里只留下 apk 源清理：
# snapshot 的 video feed 一直是 404，留着会让 `apk update` 每次报错。
cat > "$UDIR/00-clean-apk-feeds" <<'EOF'
#!/bin/sh
sed -i '\#/video/packages.adb#d' /etc/apk/repositories.d/distfeeds.list 2>/dev/null
exit 0
EOF
chmod +x "$UDIR/00-clean-apk-feeds"

if [ "$AN758X" != 1 ] && [ "$OPENONU_BCM" != 1 ]; then
# ---- DHCP 池：从 .2 开始，依次分配 -----------------------------------------
# OpenWrt 默认 start=100 / limit=150（.100–.249），用久了地址看着乱。
# 这里改成 .2 起、放到 .249（limit=248），并按 start 顺序发号。
# 只在 lan 这个 dhcp 段存在时动手，旁路由/单臂这种没 lan 池的场景不影响。
cat > "$UDIR/97-dhcp-pool" <<'EOF'
#!/bin/sh
if uci -q get dhcp.lan >/dev/null 2>&1; then
	uci set dhcp.lan.start='2'
	uci set dhcp.lan.limit='248'
	uci commit dhcp
fi
exit 0
EOF
chmod +x "$UDIR/97-dhcp-pool"

# ---- IPv6 relay (bridge ONT without DHCPv6-PD) ----
cat > "$UDIR/98-ipv6-relay" <<'EOF'
#!/bin/sh
if uci -q get network.wan6 >/dev/null && [ "$(uci -q get dhcp.lan.ra)" != "relay" ]; then
	uci set dhcp.lan.dhcpv6='relay'
	uci set dhcp.lan.ra='relay'
	uci set dhcp.lan.ndp='relay'
	uci -q delete dhcp.lan.ra_flags
	uci set dhcp.wan6='dhcp'
	uci set dhcp.wan6.interface='wan6'
	uci set dhcp.wan6.master='1'
	uci set dhcp.wan6.ra='relay'
	uci set dhcp.wan6.dhcpv6='relay'
	uci set dhcp.wan6.ndp='relay'
	uci commit dhcp
fi
exit 0
EOF
chmod +x "$UDIR/98-ipv6-relay"
fi

# ---- AN758x: 默认主题固定为 WRT_THEME（首启写 luci.main.mediaurlbase）----
if [ "$AN758X" = 1 ]; then
	cat > "$UDIR/999-luci-theme" <<EOF
#!/bin/sh
uci -q set luci.main.mediaurlbase='/luci-static/$WRT_THEME'
uci -q commit luci
exit 0
EOF
	chmod +x "$UDIR/999-luci-theme"
	echo "AN758x: default theme -> $WRT_THEME"
fi

# ---- AN758x: 旧默认网络清理 + 硬件加速默认打开 -------------------------------
# 1) 不再自动创建 IPTV 二层桥（br-iptv）；升级保留的旧网段/zone 也清掉
# 2) 去掉旧配置里残留的 wg / tailscale0 接口
# 3) 上游 99_hg5580a_board_defaults 会把 flow_offloading* 钉成 0；文件名必须排在
#    它后面（99_zz... 大于 99_h...），首启/升级后再设成 1
if [ "$AN758X" = 1 ]; then
	cat > "$UDIR/99_zz-pon-net-defaults" <<'EOF'
#!/bin/sh
uci -q delete network.iptv_vlan
uci -q delete network.iptv_bridge
uci -q delete network.iptv
for sec in $(uci -q show network | sed -n "s/^network\.\([^.=]*\)\.proto='wireguard'$/\1/p; s/^network\.\([^.=]*\)\.proto='tailscale'$/\1/p"); do
	uci -q delete "network.$sec"
done
uci -q commit network
uci -q delete firewall.iptv
uci -q commit firewall
if [ "$(uci -q get rtp2httpd.@instance[0].upstream_interface_multicast)" = "br-iptv" ]; then
	uci -q delete rtp2httpd.@instance[0].upstream_interface_multicast
	uci -q commit rtp2httpd
fi
uci -q set firewall.@defaults[0].flow_offloading='1'
uci -q set firewall.@defaults[0].flow_offloading_hw='1'
uci -q commit firewall
exit 0
EOF
	chmod +x "$UDIR/99_zz-pon-net-defaults"
	echo "AN758x: old br-iptv/tailscale0/wg defaults removed; hardware offload -> on"
fi

# ==============================================================================
# ITV (IPTV) multicast — firmware-fixed into the firewall
#   zone lives in the shipped /etc/config/firewall (see target-patch/itv/),
#   uci-defaults + hotplug guarantee route + IGMPv2 at runtime.
# ==============================================================================
if [ "$OPENONU_BCM" != 1 ]; then
	bash "$GITHUB_WORKSPACE/Scripts/Inject-ITV.sh"
fi

# ==============================================================================
# rockchip U-Boot 兜底：上游 2026-12-15 合并后 package/boot/uboot-rockchip/Makefile
# 的 Build/InstallDev 改成优先按 UBOOT_IMAGE 拷贝，但 U-Boot/Default 里
# UBOOT_IMAGE:=u-boot-rockchip.bin 在合并冲突中丢了（官方 OpenWrt 仍在），
# 结果默认的 u-boot.bin 顶替了组合镜像，镜像阶段 dd 找不到
# <variant>-u-boot-rockchip.bin。这里按官方版补回默认值。
# ==============================================================================
UB_MK="./package/boot/uboot-rockchip/Makefile"
if [ -f "$UB_MK" ] && ! awk '/^define U-Boot\/Default$/{f=1} f&&/^endef$/{exit} f{print}' "$UB_MK" | grep -q 'UBOOT_IMAGE'; then
	awk '
		/^define U-Boot\/Default$/ { inblk = 1 }
		inblk && /BUILD_TARGET:=rockchip/ { print; print "  UBOOT_IMAGE:=u-boot-rockchip.bin"; next }
		inblk && /^endef$/ { inblk = 0 }
		{ print }
	' "$UB_MK" > "$UB_MK.tmp" && mv "$UB_MK.tmp" "$UB_MK"
	echo "uboot-rockchip: restored UBOOT_IMAGE:=u-boot-rockchip.bin in U-Boot/Default"
else
	echo "uboot-rockchip: UBOOT_IMAGE already present or Makefile missing, skip"
fi

# ==============================================================================
# Platform specific injection
# ==============================================================================
CFG_LC="${WRT_CONFIG,,}"

case "$CFG_LC" in
*rt28*)
	# Hugsun RT28 (RK3528 + RTL8367B switch + MT7916 WiFi)
	bash "$GITHUB_WORKSPACE/Scripts/Inject-RT28.sh"
	;;
*r28s*)
	# NanoPi R28S (RK3528A, dual GbE + AIC8800 WiFi)
	bash "$GITHUB_WORKSPACE/Scripts/Inject-R28S.sh"
	;;
*re-ss-01*|*re-cs-02*)
	# 亚瑟 / 雅典娜 — 设备定义官方树里都有，只需要把 eMMC 数据分区挂到 /opt
	bash "$GITHUB_WORKSPACE/Scripts/Inject-JDCLOUD.sh"
	;;
pon-*)
	# OpenONU/AN758x：PON 驱动/用户态/补丁全部由上游负责（package/pon +
	# scripts/patch-feeds.py），这里只保留 IP / 主题 / 自定义包三项定制。
	echo "AN758x: PON 栈由上游提供，无额外注入"
	;;
openonu-bcm*)
	# OpenONU/OpenONU BCM685xx（TEWA-1108V）：驱动/用户态/补丁/主题全部由上游提供。
	echo "OpenONU BCM685xx: Linux 7.4 stack provided by upstream OpenONU/OpenONU"
	;;
*1108v*|*bcm685xx*)
	# 天翼 TEWA-1108V（BCM68560_B1）：target/驱动/包由 crysister/bcm685xx-immortalwrt
	# 上游树提供（target/linux/bcmbca + bcm685xx-packages feed），不需要额外平台注入。
	echo "BCM685xx (TEWA-1108V): using upstream in-tree support (no injection needed)"
	;;
*)
	# 本仓库只维护 ARM 实机（rockchip / qualcommax / airoha / bcmbca）；ARMSR / x86 已整体移除。
	echo "WARN: unknown config '$WRT_CONFIG' — no platform injection applied"
	;;
esac

# ---- Qualcommax platform tweaks (NSS offload only exists on ipq807x) ----
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	echo "CONFIG_FEED_nss_packages=n" >> ./.config
	echo "CONFIG_FEED_sqm_scripts_nss=n" >> ./.config
	echo "CONFIG_NSS_FIRMWARE_VERSION_11_4=n" >> ./.config
	echo "CONFIG_NSS_FIRMWARE_VERSION_12_5=y" >> ./.config
	echo "CONFIG_PACKAGE_kmod-usb-serial-qualcomm=y" >> ./.config
fi
