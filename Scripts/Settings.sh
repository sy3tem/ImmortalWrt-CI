#!/bin/bash
# SPDX-License-Identifier: MIT
# ImmortalWrt unified build — per-config settings / source-tree injection.
#
# Called with CWD = the cloned source tree root ($GITHUB_WORKSPACE/wrt).
# Receives WRT_CONFIG / WRT_TARGET via env.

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

# ---- apk feed = official (snapshots) ----
# dependency chain: IMAGEOPT -> VERSIONOPT -> VERSION_REPO (all three required,
# otherwise kconfig silently drops the repo and the source never takes effect).
echo 'CONFIG_IMAGEOPT=y' >> ./.config
echo 'CONFIG_VERSIONOPT=y' >> ./.config
echo 'CONFIG_VERSION_REPO="https://downloads.immortalwrt.org/snapshots"' >> ./.config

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

# ==============================================================================
# ITV (IPTV) multicast — firmware-fixed into the firewall
#   zone lives in the shipped /etc/config/firewall (see target-patch/itv/),
#   uci-defaults + hotplug guarantee route + IGMPv2 at runtime.
# ==============================================================================
case "${WRT_CONFIG,,}" in
zwrt-*)
	# ZTE 变体改用 luci-app-zte-iptv 自带方案，不再叠加 Inject-ITV 的 itv zone
	echo "ITV: zwrt variant -> luci-app-zte-iptv (Inject-ITV skipped)"
	;;
*)
	bash "$GITHUB_WORKSPACE/Scripts/Inject-ITV.sh"
	;;
esac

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
	# Airoha PON ONT —— 设备树/board.d/UBI 布局都由 ponwrt 上游负责，
	# 这里只补两个小东西：概览温度（/sbin/tempinfo）和 hardware 页空值兜底。
	# 无 eMMC：没有 /opt 数据分区，也没有 opt-partition 脚本；不带 open-box。
	bash "$GITHUB_WORKSPACE/Scripts/Inject-PON.sh"
	;;
zwrt-*)
	# ZTE ZX279133 / ZX279132（fxfall/ZWRT）—— 设备支持全在上游树里，
	# 这里只叠一层 CI 基线补丁（默认主题 argon，见 target-patch/zwrt/）。
	# Inject-ZTE 里变体补丁失败会直接 exit 1（半成品不能发），这里把退出码透传，
	# 别让 defconfig/编译在缺补丁的树上继续跑。
	bash "$GITHUB_WORKSPACE/Scripts/Inject-ZTE.sh" || {
		echo "::error::Inject-ZTE.sh 失败，中止（避免编出缺补丁的半成品）"
		exit 1
	}
	# ---- 只保留 MTK 无线菜单（vendor mtwifi 变体）-------------------------
	# vendor 驱动不走 nl80211，LuCI 自带「无线」页只会显示 Generic unknown；
	# 上游另做了 MTK 页面（admin/network/mtwifi）。这里把标准无线菜单摘掉，
	# 只留 MTK 无线菜单。开源 mt76 变体保留标准无线页，不执行本段。
	case "${WRT_CONFIG,,}" in
	*wifi*)
		case "${WRT_CONFIG,,}" in
		*mt76*) : ;;
		*) python3 "$GITHUB_WORKSPACE/Scripts/_hide_wireless_menu.py" ;;
		esac
		;;
	esac
	;;
*)
	# 本仓库只维护 ARM 实机（rockchip / qualcommax）；ARMSR / x86 已整体移除。
	echo "WARN: unknown config '$WRT_CONFIG' — no platform injection applied"
	;;
esac

# ---- no-WiFi variant: strip all wireless packages (works for every platform) ----
if [[ "$CFG_LC" == *nowifi* ]]; then
	cat >> ./.config <<'EOF'
# --- no-WiFi variant: strip wireless stack ---
CONFIG_PACKAGE_kmod-ath=n
CONFIG_PACKAGE_kmod-ath11k=n
CONFIG_PACKAGE_kmod-ath11k-ahb=n
CONFIG_PACKAGE_kmod-ath11k-pci=n
CONFIG_PACKAGE_ath11k-firmware-ipq6018=n
CONFIG_PACKAGE_ath11k-firmware-ipq6018-ddwrt=n
CONFIG_PACKAGE_ath11k-firmware-qcn9074=n
CONFIG_PACKAGE_ath11k-firmware-qcn9074-ddwrt=n
CONFIG_PACKAGE_kmod-mac80211=n
CONFIG_PACKAGE_hostapd-common=n
CONFIG_PACKAGE_wpad-openssl=n
CONFIG_PACKAGE_wpad-basic-mbedtls=n
CONFIG_PACKAGE_wifi-scripts=n
CONFIG_PACKAGE_kmod-aic8800-sdio=n
CONFIG_PACKAGE_aic8800-sdio-firmware=n
CONFIG_PACKAGE_kmod-bluetooth=n
EOF
	echo "no-WiFi variant: wireless packages disabled"
fi

# ---- Qualcommax platform tweaks (NSS offload only exists on ipq807x) ----
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	echo "CONFIG_FEED_nss_packages=n" >> ./.config
	echo "CONFIG_FEED_sqm_scripts_nss=n" >> ./.config
	echo "CONFIG_NSS_FIRMWARE_VERSION_11_4=n" >> ./.config
	echo "CONFIG_NSS_FIRMWARE_VERSION_12_5=y" >> ./.config
	echo "CONFIG_PACKAGE_kmod-usb-serial-qualcomm=y" >> ./.config
fi
