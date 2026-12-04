#!/bin/bash
# SPDX-License-Identifier: MIT
# Post-defconfig fixups. Runs AFTER `make defconfig`, with CWD = tree root.
#
# WHY this exists:
#   A device's DEVICE_PACKAGES (from image/*.mk or ipq60xx.mk) are emitted into
#   .config as CONFIG_TARGET_DEVICE_PACKAGES_<target>_DEVICE_<dev>="..." and are
#   FORCE-INSTALLED into the rootfs — setting CONFIG_PACKAGE_<x>=n does NOT
#   remove them. So for the *-NOWIFI* variants that string must be trimmed here,
#   after defconfig has regenerated it.

set -e

# ---- 主机工具链复用：确认没被 defconfig 静默丢掉 ----------------------------
# Scripts/Prepare-Build-Host.sh 在 defconfig 之前往 .config 里塞了这几项；
# 如果源码树不认这些符号，kconfig 会无声丢弃 —— 那就等于白改了，这里喊出来。
if [ -f .config ]; then
	if grep -q '^CONFIG_BPF_TOOLCHAIN_HOST=y' .config; then
		echo "post-defconfig: BPF toolchain = host LLVM（没编 llvm-bpf）"
	elif grep -q 'config BPF_TOOLCHAIN_HOST' toolchain/Config.in 2>/dev/null; then
		echo "::warning::CONFIG_BPF_TOOLCHAIN_HOST 被 defconfig 丢掉了，llvm-bpf 会照常自己编"
	fi

	if grep -q 'CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT=' .config; then
		echo "post-defconfig: Go bootstrap = runner GOROOT"
	elif grep -rqs 'CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT' feeds/packages/lang/golang/ 2>/dev/null; then
		echo "::warning::CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT 被丢掉了，Go bootstrap 会自己编"
	fi

	PY_MK=feeds/packages/lang/python/python3/Makefile
	if [ -f "$PY_MK" ] && ! awk '/^HOST_CONFIGURE_ARGS/{f=1} f{print} f && /^$/{exit}' "$PY_MK" | grep -q -- '--disable-optimizations'; then
		echo "::warning::host python 仍是 --enable-optimizations（PGO 会拖慢构建）"
	fi
fi

# ---- ZTE（ZWRT）：单 profile + 内核 FIT 不能带 initrd ----------------------
# 1) 设备必须真的被选中：没选中就是编了一份空 target，白烧 90 分钟。
# 2) ZWRT 的 image/Config.in 只在 !MULTI_PROFILE 时打开
#    TARGET_ROOTFS_INITRAMFS_SEPARATE；没打开却还留着 INITRAMFS=y，内核 FIT 会把
#    initrd 一起打进去，塞不进 zxboot 的 32 MiB kernel1 槽。这里兜底关掉，
#    至少保证这一轮能产出可刷的 sysupgrade.bin。
# 3) NPU/PON 栈不在 .config 里就早失败（最终还有 WRT-CORE 查 .manifest 兜底）。
if [[ "${WRT_CONFIG^^}" == ZWRT-* ]]; then
	dev="$(grep -oE '^CONFIG_TARGET(_DEVICE)?_zte_zx279133_DEVICE_[^=]+' .config 2>/dev/null | sed 's/^.*_DEVICE_//' | head -n1)"
	if [ -n "$dev" ]; then
		echo "post-defconfig: ZTE device = $dev"
	else
		echo "::error::ZWRT 配置里没有选中任何 zte/zx279133 设备"
		# 排障信息：设备符号到底有没有进元数据/配没进 .config
		echo "---- .config 里的 CONFIG_TARGET_zte* ----"
		grep -E 'CONFIG_TARGET_zte' .config | head -40 || true
		echo "---- 生成的设备元数据 ----"
		grep -n 'cmdc_hx5\|zte_g7615v2' tmp/.config-target.in 2>/dev/null | head -8 || true
		grep -n 'cmdc_hx5\|zte_g7615v2' .config 2>/dev/null | head -8 || true
		for f in tmp/.targetinfo tmp/.config-target.in; do
			if [ -f "$f" ]; then
				echo "$f: $(grep -c 'zte_g7615v2' "$f" || true) hits"
			else
				echo "$f: missing"
			fi
		done
		echo "---- image/ 下的板级定义 ----"
		ls -l target/linux/zte/image/boards/community/ 2>/dev/null || true
		grep -rn "Device/zte_g7615v2" target/linux/zte/image/ 2>/dev/null || true
		echo "---- 时间线 / include 行 ----"
		stat -c '%y  %n' tmp/.targetinfo target/linux/zte/image/Makefile \
			target/linux/zte/image/boards/community/zte_g7615v2.mk 2>/dev/null || true
		grep -n "boards/community" target/linux/zte/image/Makefile 2>/dev/null || true
		echo "---- 元数据生成脚本看的设备列表（DUMP）----"
		grep -c "Target-Profile" tmp/.targetinfo 2>/dev/null || true
		exit 1
	fi

	if grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y' .config ||
		grep -q '^CONFIG_USES_SEPARATE_INITRAMFS=y' .config; then
		echo "post-defconfig: initramfs 与内核 FIT 分开（kernel FIT 保持纯 FIT）"
	else
		echo "::warning::INITRAMFS_SEPARATE 没开，关掉 INITRAMFS 以免 initrd 挤爆 kernel1 槽"
		sed -i 's/^CONFIG_TARGET_ROOTFS_INITRAMFS=y/# CONFIG_TARGET_ROOTFS_INITRAMFS is not set/' .config
	fi

	missing=""
	# MULTI_PROFILE 配置下 DEVICE_PACKAGES 不展开成 CONFIG_PACKAGE_*，只留在
	# CONFIG_TARGET_DEVICE_PACKAGES_<target>_<sub>_DEVICE_<dev>="..." 里（装机时
	# 照样强制安装）。两种写法都认，避免误判。
	devpkgs="$(grep -h '^CONFIG_TARGET_DEVICE_PACKAGES_' .config 2>/dev/null | tr '\n' ' ')"
	for sym in kmod-zte-npu kmod-zte-fnoffload zte-core \
		kmod-zte-direct-ge kmod-zte-npu-pon zte-pon-tools; do
		grep -q "^CONFIG_PACKAGE_${sym}=y" .config && continue
		printf '%s' "$devpkgs" | grep -qE "(^|[ \"])${sym}([ \"\$]|$)" && continue
		missing="$missing $sym"
	done
	if [ -n "$missing" ]; then
		echo "::error::ZWRT 缺少 ZTE 包:$missing"
		exit 1
	fi
	echo "post-defconfig: ZTE 栈齐全（NPU + PON + 用户态）"

	# ---- Wi-Fi 隔离（2026-12-03 反馈）------------------------------------
	# 不带 Wi-Fi 的机型（HX5 这类光猫没有无线）不能把无线栈编进镜像：无线驱动
	# 一加载就会去碰 PCIe 根复合体，在没 Wi-Fi 的板子上探测就是挂死。
	# 配置名里带 wifi / g7615v2 的才算「有 Wi-Fi 的机型」。
	case "${WRT_CONFIG^^}" in
	*WIFI*|*MT76*)
		echo "post-defconfig: ${WRT_CONFIG} 是 Wi-Fi 机型，跳过无线隔离检查"
		;;
	*)
		wifi_bad=""
		for sym in kmod-mac80211 kmod-cfg80211 kmod-mt76-core kmod-mt76-connac \
			kmod-mt7915e kmod-mt7916-firmware kmod-zte-mt7916-mtwifi \
			zte-mtwifi-support wifi-scripts hostapd wpad-openssl wpad-basic-mbedtls; do
			grep -q "^CONFIG_PACKAGE_${sym}=y" .config && wifi_bad="$wifi_bad $sym"
		done
		if [ -n "$wifi_bad" ]; then
			echo "::error::不带 Wi-Fi 的 ZTE 机型编进了无线包:$wifi_bad"
			exit 1
		fi
		echo "post-defconfig: 无线隔离 OK（无 Wi-Fi 机型未编入任何无线栈）"
		;;
	esac

	# ---- 去掉 WireGuard 的 LuCI 协议插件 ----------------------------------
	# luci-proto-wireguard 来自上游 target/linux/zte/zx279133/target.mk 的
	# DEFAULT_PACKAGES。设备配置里的 CONFIG_PACKAGE_luci-proto-wireguard=n 会被
	# defconfig 的默认值重新拉回 =y（实测 26.12.04 两版镜像里都还在），
	# 所以只能在 defconfig 之后硬改。kmod-wireguard / wireguard-tools 保留。
	if grep -q '^CONFIG_PACKAGE_luci-proto-wireguard=y' .config; then
		sed -i 's/^CONFIG_PACKAGE_luci-proto-wireguard=y/# CONFIG_PACKAGE_luci-proto-wireguard is not set/' .config
		echo "post-defconfig: 关掉 luci-proto-wireguard（上游 DEFAULT_PACKAGES 强带）"
	fi

	# ---- 只保留 luci-theme-vantage，去掉其它主题省空间 -------------------
	# 上游 zte target.mk / pon-onus.mk 的 DEVICE_PACKAGES 里带着
	# luci-theme-bootstrap + luci-theme-design；现在默认主题是 vantage，
	# 这两个纯占空间。_trim_themes.py 会同时清 .config 的 PACKAGE 行和
	# CONFIG_TARGET_DEVICE_PACKAGES_* 列表（后者是 force-install 的来源）。
	# 脚本自带保护：没有选中 luci-theme-vantage 就什么都不删。
	python3 "$GITHUB_WORKSPACE/Scripts/_trim_themes.py" || true
fi

if [[ "${WRT_CONFIG^^}" != *NOWIFI* ]]; then
	echo "post-defconfig: not a NOWIFI config, nothing to trim"
	exit 0
fi

echo "post-defconfig: trimming WiFi packages from device package lists"
python3 "$GITHUB_WORKSPACE/Scripts/_trim_wifi.py"
echo "post-defconfig: done"
