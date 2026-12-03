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
	local p="$1" name
	name="$(basename "$p")"
	if git apply --whitespace=nowarn "$p" 2>/dev/null; then
		echo "[1] applied $name"
	elif git apply --3way --whitespace=nowarn "$p" 2>/dev/null; then
		echo "[1] applied $name (3-way)"
	else
		echo "::warning::补丁 $name 打不上（上游文件可能已改）：$p"
		return 1
	fi
	return 0
}

for p in "$TPL"/*.patch; do
	apply_patch "$p" || true
done

for d in "$TPL"/*/; do
	[ -d "$d" ] || continue
	dname="$(basename "$d")"
	case "$CFG_LC" in
	*"$dname"*)
		echo "[1] 设备补丁目录 $dname -> 打 $WRT_CONFIG"
		for p in "$d"*.patch; do apply_patch "$p" || true; done
		;;
	*)
		echo "[1] 跳过设备补丁 $dname（$WRT_CONFIG 不匹配）"
		;;
	esac
done

# ---- 1b) 内核 7.3 不再有独立的 crypto/crc32_generic.ko ----------------------
# 内核 7.3 里 CRC32 已合并进 lib/crypto 且 base config 是 CONFIG_CRYPTO_CRC32=y
# （编译进内核，modules.builtin 里也不会列 crc32_generic.ko）。上游
# crypto.mk 的 kmod-crypto-crc32（HIDDEN，被 kmod-fs-f2fs 依赖）仍指向这个
# 不存在的文件，打包阶段报 "module 'crypto/crc32_generic.ko' is missing" 直接
# 断编译（2026-12-02 ZWRT-HX5 #3 实锤）。这里把 FILES/AUTOLOAD 摘掉让它退化
# 成空包：kmod-crypto-crc32-any 虚拟依赖照样被满足，CRC32 本身内核已内置。
CRYPTO_MK="./package/kernel/linux/modules/crypto.mk"
if [ -f "$CRYPTO_MK" ] && grep -q 'crypto/crc32_generic.ko' "$CRYPTO_MK"; then
	sed -i '/^define KernelPackage\/crypto-crc32$/,/^endef$/ { /FILES:=/d; /AUTOLOAD:=/d; }' "$CRYPTO_MK"
	if grep -q 'crypto/crc32_generic.ko' "$CRYPTO_MK"; then
		echo "::error::crypto.mk 里 crc32_generic.ko 引用没摘干净"
		exit 1
	fi
	echo "[1b] kmod-crypto-crc32 已降级为空包（内核 7.3 crc32 内置，无独立 .ko）"
else
	echo "[1b] crypto.mk 无 crc32_generic.ko 引用（上游可能已修），跳过"
fi

# ---- 1c) 内核 7.3 不再产出 snd-compress.ko --------------------------------
# 7.3 的 sound/core/Kconfig 里：
#     config SND_COMPRESS_OFFLOAD
#             tristate
# 没有 prompt 的符号不能从 .config 赋值，只能被具体驱动 select。于是 sound.mk
# 的 KCONFIG 请求 =m 会被 oldconfig 静默丢掉，sound/core/ 下不产生
# snd-compress.ko；而 SOUNDCORE_FILES / SOUNDCORE_LOAD 还列着它，打包
# kmod-sound-core 时报 "module '.../sound/core/snd-compress.ko' is missing"
# 直接断编译（2026-12-03 ZWRT-HX5 实锤）。
# compress offload 本来就是「驱动 select 才有」的能力，没人 select 就没有这个
# 模块，把引用摘掉即可，KCONFIG 那行留着无害（oldconfig 会忽略）。
SOUND_MK="./package/kernel/linux/modules/sound.mk"
if [ -f "$SOUND_MK" ] && grep -q 'snd-compress' "$SOUND_MK"; then
	sed -i -e '/^[[:space:]]*snd-compress[[:space:]]*$/d' \
	       -e '/sound\/core\/snd-compress\.ko/d' "$SOUND_MK"
	if grep -q 'snd-compress' "$SOUND_MK"; then
		echo "::error::sound.mk 里 snd-compress 引用没摘干净"
		exit 1
	fi
	echo "[1c] kmod-sound-core 去掉 snd-compress（7.3 该符号无 prompt，不产出 .ko）"
else
	echo "[1c] sound.mk 无 snd-compress 引用（上游可能已修），跳过"
fi

# ---- 2) 兜底 + 校验：首启默认主题 = argon ----
mkdir -p "$ZTE_UD"
if [ ! -f "$THEME_UD" ] || ! grep -q 'luci-static/argon' "$THEME_UD"; then
	install -D -m 755 "$TPL/99-zx279133-theme-ci" "$THEME_UD"
	echo "[2] 99-zx279133-theme-ci 已铺入（文件级兜底）"
fi
if grep -q 'luci-static/argon' "$THEME_UD"; then
	echo "[2] 默认主题 = argon（首启覆盖上游的 Design）"
else
	echo "::error::默认主题没改成 argon"
	exit 1
fi

# ---- 3) 前提校验：上游那个把主题写死成 Design 的脚本还在 ----
# 我们的文件排在它后面才生效。它要是被上游改名/删掉，这里提醒一下，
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
elif grep -q "$DEV_PROFILE" ./target/linux/zte/image/pon-onus.mk 2>/dev/null; then
	echo "[4] 设备 profile ${DEV_PROFILE#Device/} 在位"
else
	echo "::error::pon-onus.mk 里没有 $DEV_PROFILE —— 设备支持补丁没打上，或者上游删了这个 profile"
	exit 1
fi

echo "===== Inject ZWRT done ====="