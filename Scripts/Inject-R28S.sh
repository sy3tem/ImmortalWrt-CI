#!/bin/bash
# SPDX-License-Identifier: MIT
# Inject NanoPi R28S (RK3528A) support into an ImmortalWrt source tree.
#
# 1) kernel DTS              rk3528-nanopi-r28s.dts
# 2) device definition       appended to target/linux/rockchip/image/armv8.mk
# 3) U-Boot build device     nanopi-zero2-rk3528 BUILD_DEVICES += r28s
#    (R28S reuses the in-tree NanoPi Zero2 U-Boot — same RK3528A SoC)
# 4) board.d network / leds mapping
# 5) clean auto-mount of the boot partition (match the vendor's tidy layout)
# 6) /opt big partition, the vendor's own way: the image already carries the
#    partition (Build/r28s-opt-img) and a first-boot uci-defaults script
#    formats + grows it (99-auto-resize-and-mount-opt).  No reboot anywhere.
#
# Called from WRT-CORE "Custom Settings" with CWD = source tree root.
set -e

PATCH_DIR="$GITHUB_WORKSPACE/target-patch/r28s"
RK_DIR="./target/linux/rockchip"
DTS_DIR="$RK_DIR/files/arch/arm64/boot/dts/rockchip"
IMG_MK="$RK_DIR/image/armv8.mk"
BOARD_D="$RK_DIR/armv8/base-files/etc/board.d"

echo "===== Inject NanoPi R28S support ====="

# ---- 0) 上游 patches 里两处针对 R28S 的新改动 ----
# a) 2026-12-08 上游合并后新增两份 Add-devicetree-for-the-FriendlyElec-Na 补丁：
#    052 建 R76S 的 rk3576-nanopi-r76s.dts（053 要改它，不能删），
#    016-02 建 R28S 的 rk3528-nanopi-r28s.dts。第 1 步已把同名 DTS 放进
#    target/linux/rockchip/files/，prepare 时 files/ 先覆盖、补丁后应用，
#    016-02 会撞 "which already exists! ... Hunk #1 FAILED"。只删建我们这份
#    DTS 的补丁（按内容认，不按编号/名字认，免得再误删 052）。
#    files/ 里的 DTS 由 DEVICE_DTS 声明，image 阶段直接调 dtc 编译，
#    不依赖内核 Makefile 的 dtb 列表，所以 016-02 的 Makefile 行删了也不要紧。
removed=0
for p in "$RK_DIR"/patches-*/[0-9][0-9][0-9]-*-arm64-dts-rockchip-Add-devicetree-for-the-FriendlyElec-Na*.patch; do
	[ -f "$p" ] || continue
	grep -q 'rk3528-nanopi-r28s\.dts' "$p" || continue
	rm -f "$p"
	echo "[0] removed conflicting upstream R28S DTS patch: $(basename "$p")"
	removed=$((removed + 1))
done
[ "$removed" -eq 0 ] && echo "[0] no conflicting upstream R28S DTS patch found, skip"

# b) 同一批合并里，100-...-use-system-LED-for-OpenWrt.patch 多了一个改
#    rk3528-nanopi-r28s.dts 的 hunk，按上游版 DTS 的字段顺序写的（还会把 USER
#    键改成 reset）。我们的 DTS 字段顺序不同、这个键就是 user，hunk 必失败。
#    只摘掉这一节，其余板子的 sys_led 改动照旧应用。
for p in "$RK_DIR"/patches-*/[0-9][0-9][0-9]-*-use-system-LED-for-OpenWrt.patch; do
	[ -f "$p" ] || continue
	grep -q 'rk3528-nanopi-r28s\.dts' "$p" || continue
	awk '
		/^--- / { skip = ($0 ~ /\/rk3528-nanopi-r28s\.dts$/) }
		!skip
	' "$p" > "$p.tmp" && mv "$p.tmp" "$p"
	echo "[0] dropped upstream r28s hunk from $(basename "$p")"
done

# ---- 1) kernel device tree ----
mkdir -p "$DTS_DIR"
cp -f "$PATCH_DIR/rk3528-nanopi-r28s.dts" "$DTS_DIR/rk3528-nanopi-r28s.dts"
echo "[1] dts installed -> $DTS_DIR/rk3528-nanopi-r28s.dts"

# ---- 1b) 无 WiFi 变体：DTS 里把 SDIO0 关掉 ----
# 只裁包的话 mmc 还会去枚举 SDIO 卡、驱动缺失时反复超时重试；从 DTS 关掉整条总线最干净。
if [[ "${WRT_CONFIG^^}" == *NOWIFI* ]]; then
	cp -f "$PATCH_DIR/rk3528-nanopi-r28s-nowifi.dtsi" "$DTS_DIR/"
	if ! grep -q 'rk3528-nanopi-r28s-nowifi.dtsi' "$DTS_DIR/rk3528-nanopi-r28s.dts"; then
		printf '\n#include "rk3528-nanopi-r28s-nowifi.dtsi"\n' >> "$DTS_DIR/rk3528-nanopi-r28s.dts"
	fi
	echo "[1b] no-WiFi: SDIO0 disabled in DTS"
fi

# ---- 2) device definition ----
# 上游 2026-12-08 合并后 armv8.mk 自带 Device/friendlyarm_nanopi-r28s（2 分区、
# 没有 SUPPORTED_DEVICES，recipe 用默认的 libdeflate-gzip）。旧逻辑 grep 到同名就
# 整段跳过，我们的 r28s-opt-img / SUPPORTED_DEVICES 全部失效——12-10 出的 R28S
# 镜像退回 2 分区，/opt 没了。make 里同名 Device 后定义覆盖先定义，所以照旧把
# 我们的版本追加到末尾；上游已有 TARGET_DEVICES 条目时把那行去掉，免得列两次。
if grep -q "define Build/r28s-opt-img" "$IMG_MK"; then
	echo "[2] R28S device overrides already installed, skip"
elif grep -q "define Device/friendlyarm_nanopi-r28s" "$IMG_MK"; then
	grep -v '^TARGET_DEVICES += friendlyarm_nanopi-r28s$' "$PATCH_DIR/armv8-device-r28s.mk" >> "$IMG_MK"
	echo "[2] upstream device found -> overrode it (TARGET_DEVICES kept as is)"
else
	cat "$PATCH_DIR/armv8-device-r28s.mk" >> "$IMG_MK"
	echo "[2] device def appended -> $IMG_MK"
fi

# ---- 3) let r28s trigger the Zero2 U-Boot build ----
# Without this, pine64-img cannot find nanopi-zero2-rk3528-u-boot-rockchip.bin,
# because that U-Boot's BUILD_DEVICES only lists friendlyarm_nanopi-zero2.
UBOOT_MK="./package/boot/uboot-rockchip/Makefile"
if [ -f "$UBOOT_MK" ] && ! grep -A3 "define U-Boot/nanopi-zero2-rk3528" "$UBOOT_MK" | grep -q "friendlyarm_nanopi-r28s"; then
	sed -i '/define U-Boot\/nanopi-zero2-rk3528/,/endef/ s/friendlyarm_nanopi-zero2$/friendlyarm_nanopi-zero2 \\\n    friendlyarm_nanopi-r28s/' "$UBOOT_MK"
	echo "[3] nanopi-zero2-rk3528 U-Boot BUILD_DEVICES += r28s"
	grep -A5 "define U-Boot/nanopi-zero2-rk3528" "$UBOOT_MK" | head -8
else
	echo "[3] zero2 U-Boot already covers r28s or mk missing, skip"
fi

# ---- 4) board.d network mapping ----
# compatible prefix must match the DTS = "friendlyelec,nanopi-r28s"
# 02_network has TWO `case "$board" in` blocks (interfaces + macs) -> insert only
# once, into the FIRST one (guarded by the `done` flag).
NET="$BOARD_D/02_network"
if [ -f "$NET" ] && ! grep -q "friendlyelec,nanopi-r28s" "$NET"; then
	awk '!done && /case "\$board" in/ {
		print;
		print "\tfriendlyelec,nanopi-r28s)";
		print "\t\tucidef_set_interfaces_lan_wan \x27eth1\x27 \x27eth0\x27";
		print "\t\t;;";
		done=1;
		next
	} 1' "$NET" > "$NET.tmp" && mv "$NET.tmp" "$NET"
	cnt=$(grep -c "friendlyelec,nanopi-r28s" "$NET")
	echo "[4] 02_network mapping added (r28s count=$cnt, expect 1)"
else
	echo "[4] 02_network already has r28s or file missing, skip"
fi

# ---- 4b) board.d LED mapping ----
# LED names must match the DTS labels (wan_led/lan_led), matching vendor LuCI icons.
LEDS="$BOARD_D/01_leds"
if [ -f "$LEDS" ] && ! grep -q "friendlyelec,nanopi-r28s" "$LEDS"; then
	awk '!done && /^case \$board in/ {
		print;
		print "friendlyelec,nanopi-r28s)";
		print "\tucidef_set_led_netdev \"wan\" \"WAN\" \"wan_led\" \"eth0\"";
		print "\tucidef_set_led_netdev \"lan\" \"LAN\" \"lan_led\" \"eth1\" ;;";
		done=1;
		next
	} 1' "$LEDS" > "$LEDS.tmp" && mv "$LEDS.tmp" "$LEDS"
	cnt=$(grep -c "friendlyelec,nanopi-r28s" "$LEDS")
	echo "[4b] 01_leds mapping added (r28s count=$cnt, expect 1)"
else
	echo "[4b] 01_leds already has r28s or file missing, skip"
fi

# ---- 5) tidy auto-mount: drop the boot partition, keep /opt ----
UDIR="$RK_DIR/armv8/base-files/etc/uci-defaults"
mkdir -p "$UDIR"
cat > "$UDIR/99-r28s-clean-mount" <<'EOF'
#!/bin/sh
# R28S: clean up block-mount auto mounts so only /opt remains.
#  1) disable anon_mount/anon_swap: otherwise block-mount grabs the data
#     partition as /mnt/mmcblk0p3 before our init.d can mount it at /opt
#  2) drop every fstab mount entry except /opt
uci set fstab.@global[0].anon_mount='0'
uci set fstab.@global[0].anon_swap='0'
index=0
while uci -q get fstab.@mount[$index]; do
	target=$(uci -q get fstab.@mount[$index].target)
	case "$target" in
	/opt)
		index=$((index + 1)) ;;
	*)
		uci -q del fstab.@mount[$index] ;;
	esac
done
uci commit fstab
for m in /mnt/mmcblk0p1 /mnt/mmcblk0p3 /mnt/mmcblk2p1 /mnt/mmcblk2p3; do
	umount "$m" 2>/dev/null
	# busybox/OpenWrt has no findmnt (that is util-linux's mount-utils, which we
	# do not install), so ask /proc/mounts directly before rmdir'ing.
	awk -v m="$m" '$2 == m { found = 1 } END { exit !found }' /proc/mounts || rmdir "$m" 2>/dev/null
done
exit 0
EOF
chmod +x "$UDIR/99-r28s-clean-mount"
echo "[5] uci-defaults clean-mount installed"

# ---- 6) /opt big partition (vendor mechanism, no reboot) ----
# (a) first-boot script: format p3 + grow it to the end of the eMMC + fstab.
#     This is friendlywrt's own /etc/uci-defaults/99-auto-resize-and-mount-opt.
OPT_DEF_SRC="$PATCH_DIR/opt-partition/99-auto-resize-and-mount-opt"
mkdir -p "$UDIR"
if [ -f "$OPT_DEF_SRC" ]; then
	cp -f "$OPT_DEF_SRC" "$UDIR/99-auto-resize-and-mount-opt"
	chmod +x "$UDIR/99-auto-resize-and-mount-opt"
	echo "[6] /opt uci-defaults installed (vendor resize-and-mount)"
else
	echo "[6] 99-auto-resize-and-mount-opt not found, skip"
fi

# (b) host-side helper for Build/r28s-opt-img (adds the empty p3 to the image);
#     the device definition in target-patch/r28s/armv8-device-r28s.mk calls it
#     as $(TOPDIR)/scripts/r28s-mbr-add-part.py
MBR_SRC="$PATCH_DIR/opt-partition/mbr_add_part.py"
if [ -f "$MBR_SRC" ] && [ -d "./scripts" ]; then
	cp -f "$MBR_SRC" "./scripts/r28s-mbr-add-part.py"
	chmod +x "./scripts/r28s-mbr-add-part.py"
	echo "[6b] mbr helper installed -> scripts/r28s-mbr-add-part.py"
else
	echo "[6b] mbr_add_part.py / scripts dir missing, skip"
fi

# (c) drop the old self-made service for good.  It appended a new, unformatted
#     partition on *every* boot until the MBR ran out of the 4 primary slots,
#     and then rebooted unconditionally -- a ~30 s reboot loop.
INITD="$RK_DIR/armv8/base-files/etc/init.d"
RCD="$RK_DIR/armv8/base-files/etc/rc.d"
rm -f "$INITD/r28s-opt-partition" "$RCD/S99r28s-opt-partition"
echo "[6c] legacy r28s-opt-partition service removed (init.d + rc.d)"

echo "===== Inject R28S done ====="
