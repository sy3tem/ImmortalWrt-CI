# ImmortalWrt-CI

自己用的固件云编译仓库，跑在 GitHub Actions 上。想编哪台就进 Actions 点一下，产物直接发 Release。

## 有哪些机器

| 机器 | 平台 | 源码 |
|---|---|---|
| NanoPi R28S | rk3528 | `immortalwrt/immortalwrt` |
| Hugsun RT28 | rk3528 | 同上，外加 `target-patch/rt28` 里的补丁 |
| 京东云 亚瑟 RE-SS-01 | ipq6000 | 同上 |
| 京东云 雅典娜 RE-CS-02 | ipq6010 | 同上 |
| Nokia XG-040G-MF、FiberHome HG5585F 等光猫 | Airoha AN7581 / AN7583 | `pbs05/ponwrt` |
| CMDC HX5-9saLite 光猫 | ZTE ZX279133 | `fxfall/ZWRT` |
| ZTE ZXHN G7615V2 光猫 | ZTE ZX279133 + MT7916 | `fxfall/ZWRT` + `target-patch/zwrt/g7615v2` |

光猫的源码不一样，原因写在下面「光猫」那一节。

## 怎么开编

Actions → 选 workflow → Run workflow。

- `CONFIGS`：JSON 数组，比如 `["R28S-WIFI"]`，留空就全编
- `TEST`：只出 `.config` 不编译，几分钟，产物在运行页面的 Artifacts 里
- `PACKAGE`：临时加插件，一行一个

| workflow | 干什么 |
|---|---|
| `RK-ALL` | R28S-WIFI、R28S-NOWIFI、RT28 |
| `QCA-ALL` | 亚瑟、雅典娜各两个变体 |
| `PON-ALL` | 光猫，默认只编 `PON-AN7583` |
| `ZWRT-CI` | ZTE 光猫（ZWRT 源），默认只编 `ZWRT-HX5` |
| `WRT-TEST` | 单个配置试跑 |
| `Auto-Clean` | 每天清旧 Release，清完顺带重编一轮 |
| `Cache-Clean` | 每周清 ccache |

## 文件名

```
<源码>-<分支>-[wifi-no-]<平台>-<子目标>-<设备>-<文件系统>[-full]-sy3tem-<日期时间>.<扩展名>
```

比如：

```
immortalwrt-master-rockchip-armv8-friendlyarm_nanopi-r28s-squashfs-sysupgrade-sy3tem-26.11.22-09.51.21.img.gz
```

带 WiFi 的版本文件名里没有 wifi 段，只有 `-NOWIFI` 变体会插一个 `wifi-no-`。每次还会附一份配置快照：`Config-<配置名>-<源码>-<分支>-<时间>.txt`。

Release 按平台分开，标签是 `<平台>-<日期>`：

```
rk-26.11.22     Rockchip（R28S / RT28）
qca-26.11.22    Qualcommax（亚瑟 / 雅典娜）
pon-26.11.22    Airoha 光猫
zte-26.11.22    ZTE 光猫（ZX279133 / ZX279132）
```

同平台同一天多次构建会合并进同一个 Release，不会混到别的平台里。Auto-Clean 每天清理时也是按平台各留最新一个。

## 各平台上踩过的坑

**无 WiFi 变体**：光在 `.config` 里写 `=n` 不够。`kmod-ath`、`mac80211`、`wpad`、`wifi-scripts` 这些会被设备的 `DEVICE_PACKAGES` 强行装进 rootfs，所以 defconfig 之后还得裁一遍设备包（`Scripts/Post-Defconfig.sh`）。编完会去翻最终镜像的 `.manifest`，还剩无线包就直接失败、不发 Release。

**R28S / RT28 的 /opt**：这两台 eMMC 上有大分区，首启脚本自己找分区、格式化、挂到 `/opt`。代码在 `target-patch/r28s/` 和 `target-patch/rt28/`。

**亚瑟 / 雅典娜**：除了 `/opt`，还有 LED 点阵屏（athena-led）。`factory.bin` 的写法参考了 VIKINGYFY 那套。

**主题**：PON / ZWRT 用 [Vantage](https://github.com/anothaDev/luci-theme-vantage)（workflow 里 `WRT_THEME: vantage`，外加 `luci-app-vantage` 仪表盘和每终端流量统计），编译时现场 clone 进 `package/`，`Scripts/Packages.sh` 按配置名前缀命中。其它平台默认 argon（官方 feeds 自带）；想换第三方的 [7Dollar](https://github.com/itsmaiGe/luci-theme-7dollar) 就把 workflow 的 `WRT_THEME` 改成 `7dollar`（配色默认 `mist` 雾蓝，要关 ucode 模板预编译，脚本里已经处理）。

## 光猫

光猫用 [pbs05/ponwrt](https://github.com/pbs05/ponwrt)，不是官方 immortalwrt。PON 的驱动和用户态（`airoha-ponctl`、`airoha-pond`、`luci-app-pon`）只在它那两个 feed 里，换别的分支编出来是空的 —— 试过 Loong1996 那棵树，defconfig 之后这几个包一个都没有。

几件跟硬件有关的账：

- **1G 内存**：ponwrt 自带的 U-Boot 只会把 DTS 里的 512M 报给内核，1G 的机器也只认一半。设备上的 FIP 换成了 [Loong1996](https://github.com/Loong1996/ImmortalWrt-Airoha) 发的 `an7583-nokia-xg-040g-mf-bl31-uboot.fip`（带 DRAM 地址回绕探测），串口能看到 `dram: 1024 MiB probed`，内核 `Memory: 948640K/1048576K`。固件本身不用按容量分档。
- **不挂载**：光猫没有 eMMC，也没有独立数据分区，所以不装 block-mount / automount / mmc-utils / f2fs-tools 那一串，也没有 `/opt` 脚本。
- **不带 open-box**：那个面板要解到 `/opt`，光猫上没意义。
- **flow offload 会让防火墙挂掉**：airoha 上开 `flow_offloading` 时，`nft` 会报 `flow offload @fb: Protocol error`，整份规则事务回滚，fw4 只剩半套 —— input 链里没有 zone 分发，LAN 侧的 DHCP、SSH、LuCI 全不通。WRT-CORE 的 `99-fullcone-defaults` 对 airoha 只是「不开启」，所以 Inject-PON 再补一个 `99-pon-flow-offload-off` 首启显式置 0（升级保留配置也覆盖），其它平台照旧。
- **PPE 64K 表补丁默认不打**：`target-patch/pon/931-*.patch` 把 DRAM 表从 16K 扩到 64K，12-05 实机刷完出现「网口灯全灭、拿不到 IP」，已改成 opt-in —— 构建时设 `PON_PPE_64K=1` 才装，默认用上游表。
- **温度**：镜像里补了 `/sbin/tempinfo`，概览会显示 CPU 和光模块温度。
- **ri / bosa**：这两个 UBI 卷存 MAC、SN 和光模块校准，重建 UBI 会清空。清空之后 `ponctl status` 显示 `serial_configured: 0`、`calibration: missing`，PON 注册不上，得从整片备份写回去。

刷机按上游流程：U-Boot 网页「刷写系统」刷 `.itb`，救砖用同名的 `-initramfs-recovery.itb`。

## ZTE（ZWRT）

中兴 ZX279133 / ZX279132 用 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)：ImmortalWrt v25.12.1 + Linux 7.3 的分支，NPU 硬件转发（`kmod-zte-npu` / `fnoffload`）、原生 PON（`kmod-zte-npu-pon` / `zte-pon-tools`）、BTTL SEC 这些包只在这棵树里有，换成官方 immortalwrt 编出来是个空 target。

设备支持都在上游，仓库只叠一层补丁集：

- **补丁**：`target-patch/zwrt/*.patch`。目前只有一条 —— 首启默认主题从上游的 Design 换成 argon（新增 `99-zx279133-theme-ci`，排在上游那个脚本后面生效）。补丁打不上时 `Scripts/Inject-ZTE.sh` 会退回直接铺文件并 warning，不会卡住编译。
- **配置**：`Config/GENERAL.txt`（统一基线）+ `Config/ZWRT-<设备>.txt`（只写 ZTE 差异：target、ZTE 栈、关掉 docker / open-box）。

几件跟硬件有关的账：

- **必须单 profile**：ZWRT 的 `image/Config.in` 只在 `!TARGET_MULTI_PROFILE` 时才打开 `TARGET_ROOTFS_INITRAMFS_SEPARATE`。开着 MULTI_PROFILE 的话 initrd 会被打进内核 FIT，塞不进 zxboot 的 32 MiB `kernel1` 槽，镜像直接超限，所以配置里强制关掉。
- **不带 docker**：512 MiB 内存的光猫跑不动，内核里的 cgroup / namespace 也没开。
- **不带 open-box**：跟 Airoha 光猫同理，那个面板首启要解到 `/opt`，这里没有 eMMC。
- **分区**：32 MiB `zxboot` `kernel1` 纯 FIT 槽 + 211 MiB 共享 UBI（`ubi0:rootfs` + `ubi0:rootfs_data`），`sysupgrade.bin` 是 tar 包格式，跟原厂槽位对齐。
- **门禁**：`Post-Defconfig.sh` 先查 `.config`（设备选中、INITRAMFS_SEPARATE、ZTE 栈），编完再由 WRT-CORE 的 `Verify ZTE stack` 查最终 `.manifest`，缺驱动直接失败不发 Release。

刷机：`zxboot` 里刷 `-squashfs-sysupgrade.bin`；起不来就用同一批的 `-initramfs.itb` 走 TFTP / RAM 启动救回来。

### G7615V2（Wi-Fi 待适配）

`ZWRT-G7615V2` 是另一台 ZTE 光猫（ZX279133 + MT7916）。设备支持不在上游，全在
`target-patch/zwrt/g7615v2/0010-g7615v2-support.patch` 里（DTS、自写的 ZX279133 PCIe
主机驱动、备槽双启动链、`zmt`/`zwrt-boot-*` 工具、装机文档）。

- **补丁按配置名分目录**：`target-patch/zwrt/g7615v2/` 只在配置名带 `g7615v2` 时打，
  共用层只有 `target-patch/zwrt/*.patch`（默认主题）。所以 `ZWRT-HX5` 不会被这台机器的
  DTS/驱动影响。
- **现状是稳定版**：`CONFIG_PCIE_ZX279133` 关、`&pcie0/&pcie1` disabled、设备包不含 mt76；
  机器能用（EPON 默认、双启动可切回原厂），但没有 Wi-Fi。
- **Wi-Fi 卡点**：PCIe1（`14c3:7906` 所在根复合体）的 DBI 窗口在 ZWRT 下不译码，
  第一次读 `0x1f400050` 就 AXI 挂死。已排除的假设、OEM 寄存器对照、调试工具和
  下一步方案都写在 `docs/ZWRT-G7615V2-WIFI-HANDOFF.md`。

## 登录

- 地址：Rockchip / Qualcommax `192.168.10.1`；Airoha 光猫 `192.168.86.1`；**ZTE 光猫 `192.168.5.1`**
- root / `password`
- WiFi `DWRT` / `12345678`
- 主机名 `ImmortalWrt`

## 目录

```
.github/workflows/   WRT-CORE.yml 是编译核心，其它只是传参数调它
Config/              每个配置一个 txt；GENERAL.txt 拼在前面，PON 用 GENERAL-PON.txt
Scripts/             Settings.sh 管默认值，Packages.sh 管第三方包，Inject-*.sh 是各平台注入
target-patch/        各平台的增量文件：dts、init.d、uci-defaults
```

## 许可

MIT。设备适配和脚本是这个仓库自己的，源码归上游。
