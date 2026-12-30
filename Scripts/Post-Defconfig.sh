#!/bin/bash
# SPDX-License-Identifier: MIT
# Post-defconfig fixups. Runs AFTER `make defconfig`, with CWD = tree root.
#
# Runs after `make defconfig`, doing fixups / assertions that need the final
# .config (PON package guards, kernel assertion, R28S U-Boot selection).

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

# ---- AN758x（OpenONU）：关掉 U-Boot / TFA 包，再 defconfig 一次；断言 PON 栈 ----
# 上游 CI 在 defconfig 之后把 uboot-airoha / arm-trusted-firmware / trusted-firmware-a
# 关掉并再跑一次 defconfig（这几包只为「自己造 U-Boot」，我们不发 bootloader）。
if [[ "${WRT_CONFIG^^}" == PON-* ]] && [ -f configs/common.config ]; then
	if grep -qE '^CONFIG_PACKAGE_(uboot-airoha|arm-trusted-firmware|trusted-firmware-a)' .config; then
		sed -i -E 's/^(CONFIG_PACKAGE_(uboot-airoha|arm-trusted-firmware|trusted-firmware-a)[^=]*)=.*/# \1 is not set/' .config
		echo "post-defconfig: 关闭 uboot-airoha / TFA，重新 defconfig"
		make defconfig -j$(nproc)
	fi

	missing=""
	for sym in kmod-airoha-xpon kmod-airoha-pon-frontend airoha-ponctl airoha-pond luci-app-pon; do
		grep -q "^CONFIG_PACKAGE_${sym}=y" .config || missing="$missing $sym"
	done
	if [ -n "$missing" ]; then
		echo "::error::AN758x PON 栈缺包:$missing"
		exit 1
	fi
	echo "post-defconfig: AN758x PON 栈齐全"

	# 换成 MaoFan 后上游 common.config 的 luci-theme-openonu 必须是关掉的。
	if [ "${WRT_THEME:-}" != "openonu" ] && grep -q '^CONFIG_PACKAGE_luci-theme-openonu=y' .config; then
		echo "::error::AN758x 仍有冗余主题 luci-theme-openonu 被选中（WRT_THEME=$WRT_THEME）"
		exit 1
	fi

	# 内核固定用上游的 Linux 7.4。2026-12-25 上游把 7.4 转正（KERNEL_PATCHVER:=7.4），
	# CONFIG_TESTING_KERNEL 这个 Kconfig 符号已不存在、会被 defconfig 丢弃，改看最终
	# .config 里的 CONFIG_LINUX_7_4=y，并兼容新旧两种 Makefile 写法。
	if ! grep -q '^CONFIG_LINUX_7_4=y' .config; then
		echo "::error::AN758x 未选中 CONFIG_LINUX_7_4=y（应为 Linux 7.4）"
		exit 1
	fi
	KVER=$(grep -oP '^KERNEL_(TESTING_)?PATCHVER:=\K.*' target/linux/airoha/Makefile 2>/dev/null | head -1)
	echo "post-defconfig: AN758x kernel = $KVER"
	[ "$KVER" = "7.4" ] || { echo "::error::AN758x KERNEL_PATCHVER=$KVER，应为 7.4"; exit 1; }

	# PON 的主题是 MaoFan v1.3.2（主题 + 仪表盘 + 采集器 + STUN）；缺包时直接失败，
	# 别让 kconfig 静默丢掉包后还发一个没有主题的 Release。
	if [ "${WRT_THEME:-}" = "maofan" ]; then
		missing=""
		for sym in luci-theme-maofan luci-app-maofan maofan-data maofan-stun; do
			grep -q "^CONFIG_PACKAGE_${sym}=y" .config || missing="$missing $sym"
		done
		if [ -n "$missing" ]; then
			echo "::error::AN758x MaoFan 主题缺包:$missing"
			exit 1
		fi
		echo "post-defconfig: AN758x MaoFan 主题 + 仪表盘齐全"
	fi

	# PON 已把上游 luci-app-iptv/omcproxy 换成 rtp2httpd 那套；三者缺一不可，
	# 同时确认 luci-app-iptv 和 omcproxy 确实没被 defconfig 重新拉回来。
	missing=""
	for sym in rtp2httpd luci-app-rtp2httpd luci-i18n-rtp2httpd-zh-cn; do
		grep -q "^CONFIG_PACKAGE_${sym}=y" .config || missing="$missing $sym"
	done
	if [ -n "$missing" ]; then
		echo "::error::AN758x rtp2httpd 方案缺包:$missing"
		exit 1
	fi
	for sym in luci-app-iptv luci-i18n-iptv-zh-cn omcproxy; do
		if grep -q "^CONFIG_PACKAGE_${sym}=y" .config; then
			echo "::error::AN758x 仍选中应移除的 $sym"
			exit 1
		fi
	done
	echo "post-defconfig: AN758x rtp2httpd 方案齐全（无 luci-app-iptv/omcproxy）"

	# 默认不要硬盘休眠 / 网络共享 / WireGuard / Tailscale（它们的默认接口也一起没了）。
	defaults_bad=""
	for sym in luci-app-hd-idle luci-i18n-hd-idle-zh-cn hd-idle \
	           luci-app-samba4 luci-i18n-samba4-zh-cn samba4-server \
	           luci-proto-wireguard wireguard-tools tailscale; do
		grep -q "^CONFIG_PACKAGE_${sym}=y" .config && defaults_bad="$defaults_bad $sym"
	done
	if [ -n "$defaults_bad" ]; then
		echo "::error::AN758x 仍选中应移除的服务/接口包:$defaults_bad"
		exit 1
	fi
	echo "post-defconfig: AN758x 无硬盘休眠/网络共享/WireGuard/Tailscale"
fi

# R28S 镜像配方（pine64-img）会 dd nanopi-zero2-rk3528-u-boot-rockchip.bin，
# 对应的 U-Boot 包必须在 .config 里显式选中，否则编译阶段直接跳过、生成镜像时缺文件。
if [[ "${WRT_CONFIG^^}" == *R28S* ]]; then
	grep -q '^CONFIG_PACKAGE_u-boot-nanopi-zero2-rk3528=y' .config || {
		echo "::error::R28S 未选中 u-boot-nanopi-zero2-rk3528（镜像会缺 U-Boot）"
		exit 1
	}
	echo "post-defconfig: R28S u-boot-nanopi-zero2-rk3528 selected"
fi

# ---- 天翼 TEWA-1108V（BCM685xx）：防止 defconfig 静默丢设备 / 丢镜像 / 丢包 -------
# 配置以上游 configs/bcm685xx.config 为准；这里只做断言，不改包清单。
if [[ "${WRT_CONFIG^^}" == BCM685XX-* ]]; then
	[ -f configs/bcm685xx.config ] || { echo "::error::BCM685xx 源码树缺少 configs/bcm685xx.config"; exit 1; }

	# 单机型：必须走 target profile choice，且不能是 MULTI_PROFILE（否则会带出别的设备）
	if grep -q '^CONFIG_TARGET_MULTI_PROFILE=y$' .config; then
		echo "::error::BCM685xx 配置错误：MULTI_PROFILE 被打开（本次只编 TEWA-1108V）"
		exit 1
	fi
	grep -q '^CONFIG_TARGET_bcmbca=y$' .config && \
	grep -q '^CONFIG_TARGET_bcmbca_generic=y$' .config && \
	grep -q '^CONFIG_TARGET_bcmbca_generic_DEVICE_tianyi_tewa_1108v=y$' .config || {
		echo "::error::TEWA-1108V target 未生效（应选中 bcmbca/generic/tianyi_tewa_1108v）"
		exit 1
	}

	grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y$' .config || { echo "::error::缺少 initramfs-recovery 镜像（CONFIG_TARGET_ROOTFS_INITRAMFS）"; exit 1; }
	grep -q '^CONFIG_TARGET_ROOTFS_SQUASHFS=y$' .config || { echo "::error::缺少 squashfs sysupgrade 镜像（CONFIG_TARGET_ROOTFS_SQUASHFS）"; exit 1; }

	KVER=$(grep -oP '^KERNEL_PATCHVER:=\K.*' target/linux/bcmbca/Makefile 2>/dev/null | head -1)
	[ "$KVER" = "6.18" ] || { echo "::error::bcmbca KERNEL_PATCHVER=$KVER，应为 6.18"; exit 1; }

	missing=""
	for sym in kmod-bcm6856-sys kmod-bcm6856-rnr-offload bcm6856-rnr-offload \
	           kmod-bcm6856-pon bcm6856-pon \
	           kmod-bcm6856-fxs bcm6856-fxs-sip bcm6856-fxs-h248 \
	           luci-lib-bcm685xx-ui luci-app-bcm685xx-qos luci-app-bcm685xx-iptv; do
		grep -q "^CONFIG_PACKAGE_${sym}=y$" .config || missing="$missing $sym"
	done
	if [ -n "$missing" ]; then
		echo "::error::BCM685xx defconfig 后缺包:$missing"
		exit 1
	fi
	echo "post-defconfig: TEWA-1108V / Linux $KVER / BCM685xx 栈齐全"
fi

# ---- OpenONU/OpenONU 天翼 TEWA-1108V（Linux 7.4 Final / apk）-----------------
# 包清单以上游 configs/bcm685xx.config 为准；这里按上游 build-bcm685xx.yml 的
# assert_cfg 列表复核 target、7.4 内核、独立 initramfs、BTF 与 DAE/Honk/BCM 栈。
if [[ "${WRT_CONFIG^^}" == OPENONU-BCM* ]]; then
	[ -f configs/bcm685xx.config ] || { echo "::error::OpenONU 源码树缺少 configs/bcm685xx.config"; exit 1; }

	if grep -q '^CONFIG_TARGET_MULTI_PROFILE=y$' .config; then
		echo "::error::OpenONU BCM685xx 配置错误：MULTI_PROFILE 被打开（本次只编 TEWA-1108V）"
		exit 1
	fi
	grep -q '^CONFIG_TARGET_bcmbca=y$' .config && \
	grep -q '^CONFIG_TARGET_bcmbca_generic=y$' .config && \
	grep -q '^CONFIG_TARGET_bcmbca_generic_DEVICE_tianyi_tewa_1108v=y$' .config || {
		echo "::error::OpenONU TEWA-1108V target 未生效（应选中 bcmbca/generic/tianyi_tewa_1108v）"
		exit 1
	}

	KVER=$(grep -oP '^KERNEL_PATCHVER:=\K.*' target/linux/bcmbca/Makefile 2>/dev/null | head -1)
	[ "$KVER" = "7.4" ] || { echo "::error::bcmbca KERNEL_PATCHVER=$KVER，应为 7.4（OpenONU）"; exit 1; }

	missing=""
	CHECK_SYMS='
CONFIG_LINUX_7_4
CONFIG_USES_SEPARATE_INITRAMFS
CONFIG_TARGET_ROOTFS_INITRAMFS
CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE
CONFIG_TARGET_INITRAMFS_COMPRESSION_XZ
CONFIG_KERNEL_DEBUG_INFO_BTF
CONFIG_PACKAGE_dae
CONFIG_PACKAGE_honk
CONFIG_PACKAGE_luci-lib-daeuniverse
CONFIG_PACKAGE_luci-app-dae
CONFIG_PACKAGE_luci-app-honk
CONFIG_PACKAGE_kmod-nft-fullcone
CONFIG_PACKAGE_kmod-nft-bridge
CONFIG_PACKAGE_kmod-nft-offload
CONFIG_PACKAGE_kmod-nft-tproxy
CONFIG_PACKAGE_kmod-nft-socket
CONFIG_PACKAGE_kmod-nf-tproxy
CONFIG_PACKAGE_kmod-nft-queue
CONFIG_PACKAGE_kmod-nfnetlink-queue
CONFIG_PACKAGE_kmod-tun
CONFIG_PACKAGE_tailscale
CONFIG_PACKAGE_dnsmasq-full
CONFIG_PACKAGE_kmod-bcm6856-sys
CONFIG_PACKAGE_kmod-bcm6856-rnr-offload
CONFIG_PACKAGE_bcm6856-rnr-offload
CONFIG_PACKAGE_luci-app-bcm6856-rnr
CONFIG_PACKAGE_kmod-bcm6856-pon
CONFIG_PACKAGE_bcm6856-pon
CONFIG_PACKAGE_luci-app-bcm6856-pon
CONFIG_PACKAGE_kmod-bcm6856-fxs
CONFIG_PACKAGE_bcm6856-fxs-tools
CONFIG_PACKAGE_bcm6856-fxs-sip
CONFIG_PACKAGE_bcm6856-fxs-h248
CONFIG_PACKAGE_luci-app-bcm6856-fxs
CONFIG_PACKAGE_bcm685xx-iptv-msd
CONFIG_PACKAGE_bcm685xx-iptv-m2u-joiner
CONFIG_PACKAGE_bcm685xx-mwan-tcn
CONFIG_PACKAGE_bcm685xx-fault-logd
CONFIG_PACKAGE_luci-lib-bcm685xx-ui
CONFIG_PACKAGE_luci-app-bcm685xx-oc
CONFIG_PACKAGE_luci-app-bcm685xx-qos
CONFIG_PACKAGE_luci-app-bcm685xx-multiwan
CONFIG_PACKAGE_luci-app-bcm685xx-iptv
CONFIG_PACKAGE_luci-app-bcm685xx-pon-bridge
CONFIG_PACKAGE_luci-app-bcm685xx-client-stats
CONFIG_PACKAGE_luci-app-bcm685xx-status-temp
CONFIG_PACKAGE_luci-theme-openonu
CONFIG_PACKAGE_samba4-server
'
	for sym in $CHECK_SYMS; do
		grep -q "^${sym}=y$" .config || missing="$missing ${sym#CONFIG_}"
	done
	if [ -n "$missing" ]; then
		echo "::error::OpenONU BCM685xx defconfig 后缺项:$missing"
		exit 1
	fi
	echo "post-defconfig: OpenONU BCM685xx (TEWA-1108V) / Linux $KVER / DAE+Honk+BCM 栈齐全"
fi

echo "post-defconfig: done"
