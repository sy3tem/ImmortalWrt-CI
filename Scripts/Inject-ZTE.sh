#!/bin/bash
# SPDX-License-Identifier: MIT
# ZTE ZX279133 / ZX279132（ZWRT）平台注入。
#
# 跟 RK / QCA 那些平台不同，这里不需要补设备树、board.d、分区脚本 —— 设备支持
# 全在 fxfall/ZWRT 上游里，本仓库只在它上面叠一层「CI 基线」补丁：
#
#   target-patch/zwrt/*.patch   按文件名顺序 git apply；补丁是上游对齐的增量
#   target-patch/zwrt/<file>    同一个文件的副本，补丁打不上时做文件级兜底
#
# 目前只有一条：首启默认主题从上游的 Design 换成 argon（CI 基线）。
# 上游改了那个目录的写法时，补丁会失败，这里退回直接铺文件，并打 warning ——
# 编译不因此中断，但日志里会明确提示去看一眼。
#
# Called from Scripts/Settings.sh with CWD = source tree root.

set -uo pipefail

TPL="$GITHUB_WORKSPACE/target-patch/zwrt"
ZTE_UD="./target/linux/zte/zx279133/base-files/etc/uci-defaults"
THEME_UD="$ZTE_UD/99-zx279133-theme-ci"
# 所有 uci-defaults 片段统一写这里；必须在任何引用之前定义（脚本开了 set -u，
# 2026-12-03 就是因为这个变量只在后面的段落里定义，前面引用直接 unbound 退出）。
UDIR="./package/base-files/files/etc/uci-defaults"

echo "===== Inject ZWRT (ZTE ZX279133) ====="

if [ ! -d "./target/linux/zte" ]; then
	echo "::error::源码树里没有 target/linux/zte —— 这个配置必须配 fxfall/ZWRT 用"
	exit 1
fi

# ---- 1) 补丁集 ------------------------------------------------------------
# 两层：
#   target-patch/zwrt/*.patch                 所有 ZTE 设备共用（CI 基线：默认主题）
#   target-patch/zwrt/<device>/*.patch        只在配置名带 <device> 时打（设备移植）
# 设备移植补丁动的是 DTS / PCIe 驱动 / 设备包，HX5 用不到也绝不能打上去。
shopt -s nullglob
CFG_LC="${WRT_CONFIG,,}"

apply_patch() {
	local p="$1" name err
	name="$(basename "$p")"
	err="$(mktemp)"
	if git apply --whitespace=nowarn "$p" 2>"$err"; then
		echo "[1] applied $name"
	elif git apply --3way --whitespace=nowarn "$p" 2>>"$err"; then
		echo "[1] applied $name (3-way)"
	else
		echo "::warning::补丁 $name 打不上（上游文件可能已改）：$p"
		echo "[1] git: $(head -3 "$err" | tr '\n' ' ')"
		rm -f "$err"
		return 1
	fi
	rm -f "$err"
	return 0
}

for p in "$TPL"/*.patch; do
	apply_patch "$p" || true
done

# 设备补丁目录必须按「基座在前、叠加在后」的顺序打：g7615v2 先于 g7615v2-wifi。
# 注意两个坑：
#   · bash glob 排序受 locale 影响（en_US.UTF-8 下 "-" 被忽略）；
#   · 目录名带结尾 "/"，字节序里 '/' (0x2F) 比 '-' (0x2D) 大，会把
#     "g7615v2-wifi/" 排到 "g7615v2/" 前面。
# 所以先去掉结尾斜杠，再用 LC_ALL=C 按字节序排。
dirs="$(printf '%s\n' "$TPL"/*/ | sed 's:/*$::' | LC_ALL=C sort)"
for d in $dirs; do
	[ -d "$d" ] || continue
	dname="$(basename "$d")"
	case "$CFG_LC" in
	*"$dname"*)
		npatch=$(ls "$d"/*.patch 2>/dev/null | wc -l)
		echo "[1] 设备补丁目录 $dname -> 打 $WRT_CONFIG（$npatch 个补丁）"
		for p in "$d"/*.patch; do
			if ! apply_patch "$p"; then
				# 变体补丁（*wifi*）打不上 = 这台机器的 Wi-Fi 试验版是半成品，
				# 宁可失败也别发出去让人刷。
				case "$dname" in
				*wifi*)
					echo "::error::变体补丁 $(basename "$p") 打不上，$WRT_CONFIG 会编成半成品，中止"
					exit 1
					;;
				esac
			fi
		done
		;;
	*)
		echo "[1] 跳过设备补丁 $dname（$WRT_CONFIG 不匹配）"
		;;
	esac
done

# ---- 1d) Wi-Fi 变体：242 补丁的 PCIe 段必须结构完整 -----------------------
# 0012 改的是「补丁里的补丁」——给上游 242 的 pcie-zx279133.c 段插 phase 打点。
# 这种嵌套 diff 一旦 hunk 头/行数算错，就会把内层 `++// SPDX` 这层壳吃掉，
# 落盘的 C 文件第一行变成 " *  - Dedicated ..."，编译报
#   pcie-zx279133.c:1:5: error: expected identifier or '(' before '-' token
# 上游 242 内容一变也会重演。这里直接验落盘结果，不等 C 编译器来告诉我们。
case "$CFG_LC" in
*wifi*)
	P242="./target/linux/zte/patches-7.3/242-pci-zx279133-pcie.patch"
	if [ -f "$P242" ]; then
		HDR=$(awk '/^\+\+\+ b\/drivers\/pci\/controller\/dwc\/pcie-zx279133\.c$/{getline; print; exit}' "$P242")
		FIRST=$(awk '/^\+\+\+ b\/drivers\/pci\/controller\/dwc\/pcie-zx279133\.c$/{getline; getline; print; exit}' "$P242")
		# 注意：脚本开了 pipefail，grep -q 命中就退出会让 printf 吃 SIGPIPE，
# 整条管道变成非 0 → 守卫误报。这里不加 -q，输出丢 /dev/null。
		if ! printf '%s\n' "$HDR" | grep -E '^@@ -0,0 \+1,[0-9]+ @@$' >/dev/null ||
		   [ "$FIRST" != "+// SPDX-License-Identifier: GPL-2.0-only" ]; then
			echo "::error::242 的 pcie 段被 0012 打坏（hunk=$HDR first=$FIRST）"
			exit 1
		fi
		echo "[1d] 242 pcie 段结构 OK（$HDR，首行 SPDX）"
	else
		echo "::warning::没找到 $P242，Wi-Fi 变体的 PCIe 打点没落盘"
	fi
	;;
esac

# 设备补丁会在 image/ 下新增/修改 .mk（比如 boards/community/zte_g7615v2.mk）。
# feeds update 那一步已经生成过 tmp/.targetinfo，`make defconfig` 不会因为一个新
# 的 wildcard 文件而重扫，结果设备 profile 根本不在 Kconfig 里，defconfig 静默丢掉
# CONFIG_TARGET_*_DEVICE_*，最后 Post-Defconfig 报「没有选中任何设备」。
# 清掉 metadata，强制 defconfig 重新生成。
if [ -d ./tmp ]; then
	rm -f ./tmp/.targetinfo ./tmp/.config-target.in 2>/dev/null || true
	echo "[1] 清掉 tmp/.targetinfo（设备元数据会重新生成）"
fi

# ---- 2) 兜底 + 校验：首启默认主题 = argon ----
mkdir -p "$ZTE_UD"
if [ ! -f "$THEME_UD" ] || ! grep -q 'luci-static/vantage' "$THEME_UD"; then
	install -D -m 755 "$TPL/99-zx279133-theme-ci" "$THEME_UD"
	echo "[2] 99-zx279133-theme-ci 已铺入（文件级兜底）"
fi
if grep -q 'luci-static/vantage' "$THEME_UD"; then
	echo "[2] 默认主题 = vantage（首启覆盖上游的 Design）"
else
	echo "::error::默认主题没改成 vantage"
	exit 1
fi

# ---- 2b) 默认 LAN IP 兜底：把板级默认 192.168.1.1 统一成 CI 基线 ----------
# 镜像里的 config_generate 已经是 WRT_IP（实测 16.41.39 里确实是 192.168.5.1），
# 但上游 package/zte/zte-pon-tools/files/99-zte-onu-network 会在首启**再写一次**
#   uci set network.lan.ipaddr=192.168.1.1
# 而 uci-defaults 按文件名排序执行：99-zte-default-ip < 99-zte-onu-network，
# 所以我们原来那个脚本先跑、被上游随后覆盖回 1.1 —— 这就是"IP 仍然是 1.1"的原因。
# 改成 99-zz-* 排在最后执行，只在上游写完之后再校正一次。
mkdir -p "$UDIR"
rm -f "$UDIR/99-zte-default-ip"
if [ -z "${WRT_IP:-}" ]; then
	echo "::warning::WRT_IP 为空，跳过默认 LAN IP 兜底"
else
	cat > "$UDIR/99-zz-zte-default-ip" <<'EOF'
#!/bin/sh
[ -f /etc/config/network ] || exit 0
[ -n "$(uci -q get network.lan)" ] || exit 0
cur="$(uci -q get network.lan.ipaddr)"
case "$cur" in
192.168.1.1|192.168.1.1/*)
	uci -q set network.lan.ipaddr="192.168.5.1"
	uci -q commit network
	;;
esac
exit 0
EOF
	# 把 WRT_IP 烧进脚本（构建期替换，运行期不依赖环境变量）
	sed -i "s|192.168.5.1|$WRT_IP|g" "$UDIR/99-zz-zte-default-ip"
	chmod +x "$UDIR/99-zz-zte-default-ip"
	echo "[2b] 99-zz-zte-default-ip installed (排在上游 99-zte-onu-network 之后，1.1 -> $WRT_IP)"
fi

# ---- 2c) 产品名 + mtwifi .dat 的 SSID 字段 ---------------------------------
# P6：/etc/openwrt_release 里 OPENWRT_DEVICE_PRODUCT=Generic，改成机型名。
cat > "$UDIR/98-zte-product-name" <<'EOF'
#!/bin/sh
[ -f /etc/openwrt_release ] || exit 0
. /tmp/sysinfo/board_name 2>/dev/null || true
board="$(cat /tmp/sysinfo/board_name 2>/dev/null)"
case "$board" in
zte,g7615v2) product="ZXHN G7615V2" ;;
zte,g7615*)  product="ZXHN G7615" ;;
*) exit 0 ;;
esac
sed -i "s/^OPENWRT_DEVICE_PRODUCT=.*/OPENWRT_DEVICE_PRODUCT=\"$product\"/" /etc/openwrt_release
exit 0
EOF
chmod +x "$UDIR/98-zte-product-name"
echo "[2c] 98-zte-product-name installed"

# P4：出厂 .dat 只有 SSID1=，驱动不认；同时写 SSID= 才会出现在 beacon 里。
# 只在闭源 mtwifi 变体上装（配置名含 wifi 且不含 mt76）。
case "$CFG_LC" in
*wifi*)
	case "$CFG_LC" in
	*mt76*) : ;;
	*)
		cat > "$UDIR/97-zte-mtwifi-ssid" <<'EOF'
#!/bin/sh
fixed=0
for f in /etc/wireless/mediatek/*.dat /etc/wireless/*.dat; do
	[ -f "$f" ] || continue
	if ! grep -q '^SSID=' "$f" && grep -q '^SSID1=' "$f"; then
		sed -i 's/^SSID1=\(.*\)$/SSID1=\1\nSSID=\1/' "$f"
		fixed=1
	fi
done
[ "$fixed" = 1 ] || exit 0
# .dat 只在驱动 init 时读取：重载一次让 SSID 立刻生效（只做一次）
[ -x /etc/init.d/zte-mtwifi-caldata ] && /etc/init.d/zte-mtwifi-caldata restart >/dev/null 2>&1
rmmod mt_wifi 2>/dev/null; modprobe mt_wifi 2>/dev/null
exit 0
EOF
		chmod +x "$UDIR/97-zte-mtwifi-ssid"
		echo "[2c] 97-zte-mtwifi-ssid installed (vendor mtwifi only)"
		;;
	esac
	;;
esac

# ---- 2d) 闭源 mtwifi：生成真实的 /etc/config/wireless ----------------------
# 之前镜像里根本没有 /etc/config/wireless，LuCI 无线页是空的。这里首启生成
# radio0=ra0(2.4G) / radio1=rax0(5G) 两个 ap、桥进 lan。
# 注：真正建 VAP 仍需要 vendor 用户态（/lib/wifi/mtwifi.lua + /lib/netifd/
# wireless/mtwifi.* + iwpriv），这些上游 package/zte 与 MTK 驱动源码包里都没有。
case "$CFG_LC" in
*wifi*)
	case "$CFG_LC" in
	*mt76*) : ;;
	*)
		cat > "$UDIR/96-zte-mtwifi-wireless" <<'EOF'
#!/bin/sh
[ -f /etc/config/wireless ] && exit 0
cat > /etc/config/wireless <<'WEOF'
config wifi-device 'radio0'
	option type 'mac80211'
	option path 'platform/zte-wifi0'
	option band '2g'
	option channel 'auto'
	option htmode 'HE40'
	option disabled '0'

config wifi-device 'radio1'
	option type 'mac80211'
	option path 'platform/zte-wifi1'
	option band '5g'
	option channel 'auto'
	option htmode 'HE160'
	option disabled '0'

config wifi-iface 'default_radio0'
	option device 'radio0'
	option network 'lan'
	option mode 'ap'
	option ssid 'ImmortalWrt-2.4G'
	option encryption 'none'

config wifi-iface 'default_radio1'
	option device 'radio1'
	option network 'lan'
	option mode 'ap'
	option ssid 'ImmortalWrt-5G'
	option encryption 'none'
WEOF
exit 0
EOF
		chmod +x "$UDIR/96-zte-mtwifi-wireless"
		echo "[2d] 96-zte-mtwifi-wireless installed (radio0=ra0/radio1=rax0)"
		;;
	esac
	;;
esac

# ---- 3) fw4 硬件流表兜底：跟 AN7583(ponwrt) 同一个坑 ----------------------
# 症状：能起，但 LAN 侧拿不到 IP，SSH/LuCI 全不通。
# 根因：firewall 默认项里开 flow_offloading / flow_offloading_hw 时，NPU 平台上
#       nft 加载规则报 "flow offload @fb: Protocol error"，整份 ruleset 事务回滚，
#       fw4 只剩半套 —— input 链没有 zone 分发规则，LAN 侧的 DHCP/DNS/SSH/LuCI
#       全被丢掉。
# 来源：CI 的 /etc/uci-defaults/99-fullcone-defaults 对 zte/* 走 *) 分支会打开它，
#       上游 target/linux/zte/zx279133/base-files/etc/uci-defaults/98-sr1010-defaults
#       首启也会打开。两者都排在前面，这里写一个 99-zte-*（字典序在 99-fullcone-*
#       之后）在首启最后一步关掉。要硬件卸载时再单独开。
mkdir -p "$UDIR"
cat > "$UDIR/99-zte-flow-offload-off" <<'EOF'
#!/bin/sh
# ZTE ZX279133/132: fw4 的 flow offloading 会让整份 nft ruleset 加载失败
# （flow offload @fb: Protocol error → 事务回滚 → input 链无 zone 分发 →
#  LAN 拿不到 IP）。默认关掉，需要时再在 LuCI/uci 里单独打开。
[ -f /etc/config/firewall ] || exit 0
uci -q get firewall.@defaults[0] >/dev/null 2>&1 || exit 0
uci -q set firewall.@defaults[0].flow_offloading='0'
uci -q set firewall.@defaults[0].flow_offloading_hw='0'
uci -q commit firewall
exit 0
EOF
chmod +x "$UDIR/99-zte-flow-offload-off"
echo "[3] 99-zte-flow-offload-off installed (fw4 flow offload 默认关闭)"

# ---- 3b) 上游那个把主题写死成 Design 的脚本还在吗 ----
# 我们的主题文件排在它后面才生效。它要是被上游改名/删掉，这里提醒一下，
# 不中断（argon 照样会被装进镜像，只是首启没人去改 mediaurlbase）。
if [ -f "$ZTE_UD/99-zx279133-theme" ]; then
	echo "[3] 上游 99-zx279133-theme 在位，我们的脚本排在它后面"
else
	echo "::warning::上游 99-zx279133-theme 不见了（改了名？），确认 argon 首启默认是否还有效"
fi

# ---- 4) ZTE 栈落点自检：对应 profile 必须在这棵树里 ----
for f in "./target/linux/zte/image/pon-onus.mk" \
	"./target/linux/zte/zx279133/target.mk" \
	"./target/linux/zte/image/Config.in"; do
	[ -f "$f" ] || echo "::warning::没找到 $f —— ZWRT 目录结构和上游对不上了"
done

case "$CFG_LC" in
*hx5*)      DEV_PROFILE="Device/cmdc_hx5-9salite" ;;
*g7615v2*)  DEV_PROFILE="Device/zte_g7615v2" ;;
*)          DEV_PROFILE="" ;;
esac
if [ -z "$DEV_PROFILE" ]; then
	echo "::warning::不认识 $WRT_CONFIG 对应哪个 Device/<profile>，跳过 profile 自检"
elif grep -rq "$DEV_PROFILE" ./target/linux/zte/image/ 2>/dev/null; then
	echo "[4] 设备 profile ${DEV_PROFILE#Device/} 在位"
else
	echo "::error::target/linux/zte/image/ 里没有 $DEV_PROFILE —— 设备支持补丁没打上，或者上游删了这个 profile"
	exit 1
fi

echo "===== Inject ZWRT done ====="