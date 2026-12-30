# ImmortalWrt-CI

自己用的固件云编译仓库，跑在 GitHub Actions 上。想编哪台就进 Actions 点一下，产物直接发 Release。

## 有哪些机器

| 机器 | 平台 | 源码 |
|---|---|---|
| NanoPi R28S | rk3528 | `immortalwrt/immortalwrt` |
| Hugsun RT28 | rk3528 | 同上，外加 `target-patch/rt28` 里的补丁 |
| 京东云 亚瑟 RE-SS-01 | ipq6000 | 同上 |
| 京东云 雅典娜 RE-CS-02 | ipq6010 | 同上 |
| Nokia XG-040G-MD/MF、FiberHome HG5585F/HG5580A 等光猫 | Airoha AN7581 / AN7583 | `OpenONU/AN758x` |
| 天翼 TEWA-1108V | bcmbca（BCM68560_B1） | `crysister/bcm685xx-immortalwrt` |
| 天翼 TEWA-1108V（Linux 7.4 尝鲜） | bcmbca（BCM68560_B1） | `OpenONU/OpenONU` |

光猫的源码不一样，原因写在下面「光猫」那一节。

## 怎么开编

Actions → 选 workflow → Run workflow。

- `CONFIGS`：JSON 数组，比如 `["R28S-WIFI"]`，留空就全编
- `TEST`：只出 `.config` 不编译，几分钟，产物在运行页面的 Artifacts 里
- `PACKAGE`：临时加插件，一行一个

| workflow | 干什么 |
|---|---|
| `RK-ALL` | R28S-WIFI、RT28 |
| `QCA-ALL` | 亚瑟、雅典娜（各一个带 WiFi 的配置） |
| `PON-ALL` | 光猫，默认编 `PON-AN7581` + `PON-AN7583`（各编上游全量设备） |
| `BCM-ALL` | 天翼 TEWA-1108V（BCM685xx） |
| `OPENONU-BCM` | 天翼 TEWA-1108V 的 OpenONU 固件（Linux 7.4 Final，手动触发；不挂 Auto-Clean） |
| `BCM-TOOLS` | 构建 1108V 的 U-Boot（`tewa_1108v_defconfig`）、Rust 免拆机迁移工具（aarch64-musl 静态）和 factory 备份/解包工具（路由器 aarch64-musl + PC Linux / Windows），发 `bcmtools-<日期>` Release |
| `WRT-TEST` | 单个配置试跑 |
| `Auto-Clean` | 每天清旧 Release，清完顺带重编一轮 |
| `Cache-Clean` | 每周清 ccache |

## 文件名

```
<源码>-<分支>-<平台>-<子目标>-<设备>-<文件系统>[-full]-sy3tem-<日期时间>.<扩展名>
```

比如：

```
immortalwrt-master-rockchip-armv8-friendlyarm_nanopi-r28s-squashfs-sysupgrade-sy3tem-26.11.22-09.51.21.img.gz
```

现在只维护带 WiFi 的版本。每次还会附一份配置快照：`Config-<配置名>-<源码>-<分支>-<时间>.txt`。

Release 按平台分开，标签是 `<平台>-<日期>`：

```
rk-26.11.22     Rockchip（R28S / RT28）
qca-26.11.22    Qualcommax（亚瑟 / 雅典娜）
pon-26.11.22    Airoha 光猫
bcm-26.11.22    BCM685xx（天翼 TEWA-1108V）
bcm7-26.11.22   OpenONU BCM685xx（Linux 7.4 Final，apk）
bcmtools-26.11.22  BCM685xx 刷机工具（U-Boot + migration-tools）
```

同平台同一天多次构建会合并进同一个 Release，不会混到别的平台里。Auto-Clean 每天清理时也是按平台各留最新一个。

## 各平台上踩过的坑

**R28S / RT28 的 /opt**：这两台 eMMC 上有大分区，首启脚本自己找分区、格式化、挂到 `/opt`。代码在 `target-patch/r28s/` 和 `target-patch/rt28/`。

**亚瑟 / 雅典娜**：除了 `/opt`，还有 LED 点阵屏（athena-led）。`factory.bin` 的写法参考了 VIKINGYFY 那套。


## 光猫

光猫用 [OpenONU/AN758x](https://github.com/OpenONU/AN758x)，基于官方 OpenWrt 的 AN7581/AN7583 ONU 固件树。PON 驱动（`airoha-xpon` / `airoha-pon-frontend`）、用户态（`airoha-ponctl` / `airoha-pond` / `luci-app-pon`）、硬件补丁、FullCone、DAE 都在它树里，并自带 `scripts/patch-feeds.py`（luci fullcone / upnp / ttyd / rust 裁剪）。

构建方式（**配置以上游为准**）：

- **配置**：WRT-CORE 在 `Custom Settings` 里把上游 `configs/common.config` + `configs/kernel-7.4.config` + `configs/xg040gmd.config`（AN7581）/ `configs/xg040gmf.config`（AN7583）依次拼进 `.config`；包清单、内核（Linux 7.4-rc6）、调优全部沿用上游。本仓库的 `Config/PON-AN7581.txt` / `PON-AN7583.txt` 只写 target 段和**全量设备列表**（对应上游 `build-firmware.yml` 的 14 + 2 台）。
- **定制**：IP（`192.168.86.1`）、主题（MaoFan v1.3.2，含 `luci-app-maofan` 仪表盘、`maofan-data` 采集器和 `maofan-stun`）、自定义包（`WRT_PACKAGE` 输入 + `Packages.sh` 的 `luci-app-pon-status`）。
- **其他遵循上游**：feeds 装完自动跑 `scripts/patch-feeds.py --strict`；defconfig 前按上游做法去掉 `ARTIFACTS`，defconfig 后关闭 `uboot-airoha` / `arm-trusted-firmware` / `trusted-firmware-a` 再跑一次 defconfig；编译时 `env -u CI -u GITHUB_ACTIONS`（Rust host bootstrap 在 CI=true 下会 panic）；rust 用 `download-ci-llvm=if-unchanged`。旧 ponwrt 的 `GENERAL-PON.txt` / `Inject-PON.sh` / `patch-airoha-xpon.py` / `target-patch/pon/` 及 `97-pon-net` 已删除；DHCP 池 / IPv6 relay 的 uci-defaults、immortalwrt 的 apk 源对 AN758x **不套用**。
- **主题**：用 `huladabang/luci-theme-maofan` v1.3.2 的四个包（主题/仪表盘/采集器/STUN）；上游 common.config 带入的 `luci-theme-openonu` 在 AN758x 构建时从 `.config` 关掉，不再编进镜像；`Settings.sh` 的 `999-luci-theme` 把默认主题固定成 `WRT_THEME`。`target-patch/maofan/zwrt-homepage.patch` 只同步 ZWRT 的 MaoFan **首页**改动（4 个等宽 KPI 卡、上下行合并实时速率、光路状态置顶、「网关」文案），PON 页不跟。
- **IPTV**：关掉上游 `luci-app-iptv` + `omcproxy`，改回 `rtp2httpd` 那套——`rtp2httpd` / `luci-app-rtp2httpd` 两个包（`target-patch/rtp2httpd/` 里钉的 ImmortalWrt feeds 版本）+ `Inject-ITV.sh`（itv 组播路由 / IGMPv2 / 首启启用 rtp2httpd）。不再默认建 `pon0.30` → `br-iptv` 的 IPTV 二层桥；需要时手动建 `itv` 接口。
- **默认裁剪**：关掉 `luci-app-hd-idle`（硬盘休眠）、`luci-app-samba4`（网络共享）、`tailscale` 和 `luci-proto-wireguard` / `wireguard-tools`（默认的 tailscale0 / wg）；`kmod-wireguard` 保留。
- **硬件加速**：`99_zz-pon-net-defaults` 首启打开 `flow_offloading=1` + `flow_offloading_hw=1`（PPE 硬件卸载），并清理升级保留配置里的旧 `br-iptv` / `wg` / `tailscale0` 接口配置。
- **门禁**：`Post-Defconfig.sh` 查 `.config` 里 PON 栈（`kmod-airoha-xpon` / `kmod-airoha-pon-frontend` / `airoha-ponctl` / `airoha-pond` / `luci-app-pon`）、MaoFan 四包和 rtp2httpd 三包，并确认 `luci-theme-openonu`、`luci-app-iptv`、`omcproxy` 未被选中；编完由 WRT-CORE 的 `Verify PON stack` 查最终 `.manifest`，缺包直接失败不发 Release。

几件跟硬件有关的账：

- **不挂载**：光猫没有 eMMC，也没有独立数据分区，所以不装 block-mount / automount / mmc-utils / f2fs-tools 那一串，也没有 `/opt` 脚本。
- **不带 open-box**：那个面板要解到 `/opt`，光猫上没意义。
- **不发布 bootloader**：镜像只出 `.itb`（`squashfs-sysupgrade.itb` + `initramfs-recovery.itb`），preloader / bl31 不编不发。
- **ri / bosa**：这两个 UBI 卷存 MAC、SN 和光模块校准，重建 UBI 会清空。清空之后 `ponctl status` 显示 `serial_configured: 0`、`calibration: missing`，PON 注册不上，得从整片备份写回去。

刷机按上游流程：U-Boot 网页「刷写系统」刷 `.itb`，救砖用同名的 `-initramfs-recovery.itb`。

## 天翼 TEWA-1108V（BCM685xx）

天翼 TEWA-1108V 是 Broadcom **BCM68560_B1**（2.5G×1 + 1G×3 四个网口，无 WiFi，带 FXS 电话口），
DT `brcm,bcm96856` / `brcm,bcm6856` / `tianyi,tewa-1108v`，原厂 MTD 是 `loader` + `image`。
源码用 [crysister/bcm685xx-immortalwrt](https://github.com/crysister/bcm685xx-immortalwrt) `master`：
ImmortalWrt 主线 + Linux 6.18，自带 `target/linux/bcmbca`（纯源码 XRDP 驱动），
`feeds.conf.default` 里已带 `bcm685xx-packages` feed（Runner / SYS / PON / FXS / SIP / H.248）。

构建方式（**配置以上游为准**）：

- **配置**：WRT-CORE 在 `Custom Settings` 里把上游 `configs/bcm685xx.config` 拼进 `.config`；
  `Config/BCM685XX-1108V.txt` 只留 target 段和镜像开关。默认 IP `192.168.1.1`、root / `password`。
- **产物**：`...-bcmbca-generic-tianyi_tewa_1108v-squashfs-sysupgrade-sy3tem-<时间>.itb`（Web 刷写用）
  和 `...-tianyi_tewa_1108v-initramfs-recovery-sy3tem-<时间>.itb`（内存启动 / 救援）；只发 `.itb`，不发 bootloader。
- **门禁**：`Post-Defconfig.sh` 断言单机型、目标设备、Linux 6.18、initramfs + squashfs 和 BCM685xx 核心包；
  编完 WRT-CORE 再查 `upload/*.itb` 必须全部是 TEWA-1108V、FIT 头正确、`.manifest` 里 SYS / Runner / PON / FXS 栈齐全，
  出现别的机型的镜像直接失败，不发 Release。

**刷机路线（动手前先确认机型）**：

1. **备份**：[bcm685xx-migration-tools](https://github.com/crysister/bcm685xx-migration-tools) 的 Web 向导提供全部物理 MTD 分区和 UBI 卷的逐项流式下载（带 SHA-256 校验；`--install` 前也会生成 loader 预刷备份），但 CLI 没有独立的 `backup` 子命令。
   要单独备份板级数据用 [bcm685xx-factory](https://github.com/crysister/bcm685xx-factory)（`BCM-TOOLS` Release 里有路由器 `aarch64-musl`、PC Linux `x86_64-musl` 和 Windows `x86_64.exe`）：
   在路由器上跑 `backup -o /tmp/factory.bin --raw-dir ... --extract-dir ...` 保存 64 KiB `factory` 板级数据（MAC / SN / 光模块校准）；PC 版用于离线
   `build` / `inspect` / `extract` / `unpack-ubifs`，不能对路由器实时 `backup`。备份文件和 SHA-256 都要留档。
2. **装 U-Boot**：用 `tewa_1108v_defconfig` 编 [bcm685xx-uboot](https://github.com/crysister/bcm685xx-uboot) 2026.07 得到 `u-boot.bin`，
   配套的 [bcm685xx-migration-tools](https://github.com/crysister/bcm685xx-migration-tools)（aarch64-musl 静态）由 `BCM-TOOLS` workflow 构建并发布到
   Release `bcmtools-<日期>`（上游仓库本身不发预编译 Release）。先 `bcm685xx-migration-tools --board tewa-1108v --check`、
   `--dry-run u-boot.bin`，通过后再 `--install u-boot.bin`（或直接跑 `--listen 0.0.0.0:3333` 用 Web 向导）。
   工具自动识别 `loader` + `image`，严格校验 `brcm,bcm96856` FDT，只改 loader uEnv（PEB 5→2）和 `vol_id>=20` 的 UBI 卷，
   不碰原厂卷；回退用 `--uninstall`。
3. **刷 ImmortalWrt**：上电时按住 Reset 到 6 颗指示灯流水后松手，电脑接 LAN 口访问 `http://192.168.1.1`，
   在「固件升级」上传 `...-squashfs-sysupgrade.itb`（FIT，单次 ≤64 MiB，写 `owrt` 卷并读回校验），
   再去「启动与双启动」点「立即启动第三方系统」。救援可在「内存启动」上传 `initramfs-recovery.itb`，或在 Web 恢复里重刷。
4. **回原厂**：U-Boot Web「启动与双启动」切回原厂（单次或默认），或 `bcm685xx-migration-tools --uninstall`；用备份恢复原厂卷。

 > ⚠ **每次刷机动手前必须确认设备型号**：天翼 TEWA-1108V ≠ Sony NSD-G3000T。后者是 BCM68580_B0
 > （`brcm,bcm96858`，CFE + 19 个 MTD），虽然同属 BCM685xx，U-Boot、迁移工具和固件都不能混用；
 > 更不能误刷 G100P / G7615V2 等其它网关。确认机身标签、原厂 Web 型号和 `/proc/device-tree/compatible`
 > 都对得上 TEWA-1108V / `brcm,bcm96856` 再动手；对不上就停手复核。

## OpenONU BCM685xx（天翼 TEWA-1108V，Linux 7.4 尝鲜）

源码用 [OpenONU/OpenONU](https://github.com/OpenONU/OpenONU) `main`：同样的 BCM685xx 纯源码栈，
但内核换成了 **Linux 7.4 Final**，发行版是 OpenONU（OpenWrt / **apk** 体系，不是 ImmortalWrt / opkg），
固件里带 BTF + eBPF 的 DAE / Honk、OpenONU 主题、Tailscale、Samba 4 等上游包。

- **怎么编**：Actions → `OPENONU-BCM` → Run workflow。默认只编 `OPENONU-BCM685XX`（TEWA-1108V 单设备）；
  `OPENONU-BCM685XX` 配置只固定 target 段，包清单 / 内核 / 驱动全部来自上游 `configs/bcm685xx.config`。
- **和旧 BCM 构建的区别**：feeds 按上游顺序 `update -a` → `patch-feeds.py --strict` → `update -i` → `install -a`；
  在 Clone 后额外用 `scripts/build-bcm685xx-companions.sh --mode rust` 编译固定 rev 的 `bcm685xx-factory`
  （aarch64-musl 静态）并 install 进 `files/usr/sbin`，因为上游把 factory 工具烤进 rootfs 并校验；
  不跑 `--mode uboot`（U-Boot 仍走 `BCM-TOOLS`，设备已刷）。apt 依赖补了 `dwarves` / `libdw-dev` /
  `libzstd-dev` / `python3-dev` / `cmake` / `ninja-build` / `xsltproc` / `xz-utils` / `kmod`。
- **产物 / Release**：`<源码>-<分支>-bcmbca-generic-tianyi_tewa_1108v-squashfs-sysupgrade-sy3tem-<时间>.itb`
  与同名的 `...-initramfs-recovery-...itb`，发到 **`bcm7-<日期>`** Release，与旧 crysister Linux 6.18 的
  `bcm-<日期>` 分开，避免同一天混在一起。
- **门禁**：`Post-Defconfig.sh` 按上游 `assert_cfg` 复核 target、`CONFIG_LINUX_7_4`、独立 initramfs + XZ、
  `KERNEL_DEBUG_INFO_BTF`、DAE/Honk、nft fullcone/offload/tproxy/queue、BCM6856 SYS/Runner/PON/FXS
  和 OpenONU 主题 / Samba4；编完 `Verify TEWA-1108V firmware` 再查 `.itb` 机型 / FIT 头，并确认 `.manifest`
  里 `kernel` 是 7.4、核心包齐全；缺项不发 Release。
- **从旧固件切过来**：设备当前是 ImmortalWrt（opkg），首次刷 OpenONU（apk）**不要保留配置**
  （`sysupgrade -n`，或在 U-Boot Web 恢复里刷）；上游 [README](https://github.com/OpenONU/OpenONU)
  的流程是在 U-Boot Web（`192.168.1.1`）上传 `factory.bin`，再刷 `*-squashfs-sysupgrade.itb`。
  只适用于 TEWA-1108V / `brcm,bcm96856`，不要刷 Sony NSD-G3000T 或其它 BCM685xx。

## 登录

- root / `password`
- 天翼 TEWA-1108V：`192.168.1.1`（与 U-Boot Web 恢复同地址，不同时提供），无 WiFi
- WiFi `DWRT` / `12345678`
- 主机名 `ImmortalWrt`

## 目录

```
.github/workflows/   WRT-CORE.yml 是编译核心，其它只是传参数调它
Config/              每个配置一个 txt；GENERAL.txt 拼在前面，PON / BCM 走上游 configs/
Scripts/             Settings.sh 管默认值，Packages.sh 管第三方包，Inject-*.sh 是各平台注入
target-patch/        各平台的增量文件：dts、init.d、uci-defaults
```

## 许可

MIT。设备适配和脚本是这个仓库自己的，源码归上游。
