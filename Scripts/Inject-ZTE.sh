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

# ---- 1) 补丁集 ----
shopt -s nullglob
patches=("$TPL"/*.patch)
if [ "${#patches[@]}" -eq 0 ]; then
	echo "[1] target-patch/zwrt 里没有补丁，跳过"
else
	for p in "${patches[@]}"; do
		name="$(basename "$p")"
		if git apply --whitespace=nowarn "$p" 2>/dev/null; then
			echo "[1] applied $name"
		elif git apply --3way --whitespace=nowarn "$p" 2>/dev/null; then
			echo "[1] applied $name (3-way)"
		else
			echo "::warning::补丁 $name 打不上（上游文件可能已改），改用文件级兜底"
		fi
	done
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

# ---- 4) ZTE 栈落点自检：设备 profile 和 PON/NPU 包必须在这棵树里 ----
for f in "./target/linux/zte/image/pon-onus.mk" \
	"./target/linux/zte/zx279133/target.mk" \
	"./target/linux/zte/image/Config.in"; do
	[ -f "$f" ] || echo "::warning::没找到 $f —— ZWRT 目录结构和上游对不上了"
done
if grep -q 'Device/cmdc_hx5-9salite' ./target/linux/zte/image/pon-onus.mk 2>/dev/null; then
	echo "[4] 设备 profile cmdc_hx5-9salite 在位"
else
	echo "::error::上游 pon-onus.mk 里没有 cmdc_hx5-9salite —— 这台设备不在当前 ZWRT 分支"
	exit 1
fi

echo "===== Inject ZWRT done ====="