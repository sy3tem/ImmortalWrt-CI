# 任务：为 ZTE ZXHN G7615V2（ZX279133 + MT7916）完成 ZWRT 的 Wi-Fi 适配

> **CI 仓库版说明（给接手的人 / Copilot）**
>
> 这份文档是在本地移植工作树里写的，里面的路径指本地机器（`D:\workbuddy\...`、
> WSL 的 `~/zwrt`）。在这个仓库里，对应的东西是：
>
> | 文档里说的地方 | 仓库里的位置 |
> | --- | --- |
> | 设备支持（DTS / PCIe 主机驱动 / 双启动链 / 工具 / 装机文档） | `target-patch/zwrt/g7615v2/0010-g7615v2-support.patch` —— 就是稳定版那一版：`CONFIG_PCIE_ZX279133` 关、`&pcie0/&pcie1` disabled、设备包不含 mt76 |
> | 本地 `port/` 里的增量（pinctrl `112` 补丁、`target-speed`、spimode strap、irq/trig 打点…） | **没有随文档入库**。要么照第 4 / 6.5 / 6.6 / 6.7 节重做，要么从补丁里的 `235-pci-zx279133-kconfig.patch` 和 `pcie-zx279133.c` 接着改 |
> | 构建树 `~/zwrt` | CI 里是 `git clone fxfall/ZWRT` + 上面那个补丁，workflow `ZWRT-CI`、配置 `ZWRT-G7615V2` |
> | 设备侧工具 `D:\workbuddy\ont\`（`zmt`、`sshexec.py`、`ttl_boot.py`、`zxpcidbg.ko`） | 不在仓库里，要用就按第 6 节说明从源码重编 |
> | `out/g7615v2-stable-*.{bin,itb}` | CI 跑 `ZWRT-G7615V2` 会出同结构的产物 |
>
> 在 CI 里改动时记住两条：
> 1. **别动 `ZWRT-HX5`**：设备补丁是配置名匹配才打的（`Inject-ZTE.sh` 只对
>    `*g7615v2*` 打 `target-patch/zwrt/g7615v2/*.patch`），共用部分只有主题补丁。
> 2. **补丁必须能在当前 `fxfall/ZWRT@master` 上 `git apply` 干净通过**；上游已经
>    往前走了一段，先修补丁再谈功能。
>
> 验收标准见文末第 9 节。

你接手一个已经推进到「最后一个硬骨头」的移植任务。设备在你手边可 SSH/Telnet/TTL，原厂固件已全量备份。**目标只有一个：让 `wlan0/wlan1` 起来并能开 hostapd。**

---

## 1. 硬件与环境（已核实）

| 项 | 值 |
| --- | --- |
| 设备 | ZTE ZXHN G7615V2（第二台，SN `ZTEGD4DA2136`） |
| SoC | ZTE ZXIC **ZX279133**（2×Cortex-A53 @1GHz） |
| 内存/闪存 | 512 MiB DDR3 / 512 MB SPI-NAND |
| Wi-Fi 芯片 | MediaTek **MT7916** 组合体，两个 PCIe 功能：`14c3:7906`（主设备，domain 1）+ `14c3:790a`（hif2，domain 0） |
| 网络 | 设备 IP `192.168.1.1`；原厂 telnet：`root` / `Zte521` |
| 串口 | TTL 在 **COM4**，115200n8。**只能收、不能发**（PL011 依赖 `10d00000.clock-controller`，缺 `clk40m` 父时钟一直 deferred，无法交互） |
| 构建机 | Windows + WSL2 Ubuntu。WSL 偶尔崩（`Wsl/Service/E_UNEXPECTED`），重建 `wsl --shutdown` 后重来；日志一律放 `$HOME` |

**绝对红线：不能把设备搞变砖。** 原厂 kernel1 / framework / plugin_data / wlan 校准分区必须保持原样。
回退路径：ZWRT 下 `/usr/sbin/zwrt-boot-stock && reboot`；单次启动链 `zwrt_once` 会在启动前把 `bootcmd` 撤防回 `zxboot`，所以断电后一定回原厂。

---

## 2. 代码位置

### 2.1 构建树（WSL）
```
/home/sy3tem/zwrt           # clone of https://github.com/fxfall/ZWRT (master)
```
构建：
```bash
cd ~/zwrt && export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
make -j4                                   # 全量，约 20~25 分钟
make package/kernel/mt76/compile V=s       # 只编模块，约 50 秒
make target/linux/clean                    # 改 kernel config 后必须
```
产物：`bin/targets/zte/zx279133/immortalwrt-zte-zx279133-zte_g7615v2-initramfs.itb`

### 2.2 移植工作树（Windows，源真值）
```
D:\workbuddy\zwrt-g7615v2\port\        # 与仓库路径一一对应
D:\workbuddy\zwrt-g7615v2\scripts\sync.sh   # 把 port/ 同步进 ~/zwrt
```
**所有改动写在 `port/` 里，再 `bash scripts/sync.sh` 同步，不要直接改 `~/zwrt`**（会被下次 sync 覆盖）。

### 2.3 关键文件

| 文件 | 作用 |
| --- | --- |
| `port/target/linux/zte/files/drivers/pci/controller/pcie-zx279133.c` | **我们自己写的 PCIe 主控驱动**（内核 overlay，约 900 行）。两个 root complex 都靠它 |
| `port/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133.dtsi` | SoC dtsi：pcie0@15200000 / pcie1@15202000 节点、pinctrl、ranges/dma-ranges |
| `port/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615v2.dts` | 板级 DTS：`&pcie0`/`&pcie1` status、spimode、wifi 子节点 |
| `port/target/linux/zte/patches-7.3/110-pinctrl-zx279133.patch` | pinctrl 驱动（上游版，**没有** pcie 功能） |
| `port/target/linux/zte/patches-7.3/112-pinctrl-pcie.patch` | **我们新增**：给 pinctrl 加 `pcie0`(p4-2/p4-3)、`pcie1`(p4-4/p4-5) 功能。已验证生效 |
| `port/target/linux/zte/patches-7.3/100-clk-zx279133.patch` | 时钟（无 PCIe 专用 clk，驱动里手动开关 gate） |
| `port/target/linux/zte/zx279133/config-7.3` | `CONFIG_PCIE_ZX279133=y` |
| `port/target/linux/zte/zx279133/base-files/etc/modules.d/10-zwrt-wifi` | 模块加载顺序 `cfg80211→mac80211→compat→mt76→mt76_connac_lib→mt7915e` |
| `port/target/linux/zte/zx279133/base-files/lib/firmware/mediatek/mt7916_eeprom.bin` | 4096 B 校准（从原厂 `wlan` 分区 `/caldata` 提取） |

### 2.4 参考实现（重要）
```
https://github.com/Heroicus/ZWRT-G100S-17N3   branch: main
```
- `target/linux/zte/patches-7.3/235-pci-zx279133.patch` —— PCIe 驱动原型（我们基于它改的）
- `target/linux/zte/patches-7.3/110-pinctrl-zx279133.patch` —— **含 pcie0/pcie1 功能**（我们的 112 补丁就是从这抄的，但只抄了 pcie 部分，因为整体替换会破坏 UART/NAND 引脚、导致极早期静默挂死）
- `target/linux/zte/zx279133/base-files/etc/hotplug.d/firmware/11-mt76-caldata` —— 开机从 `mtd:wlan` 提取校准 + MAC 写 `/lib/firmware`
- `package/kernel/mt76/patches/110-wifi-mt76-support-of-eeprom-file.patch` —— `mediatek,eeprom-file` 支持
- G100S 的 Wi-Fi 供电是 **PCA9535 I²C 扩展器 + U-Boot 锁存**，Linux 侧故意保持 `status="disabled"`，**不要碰**，否则会掉电

---

## 3. 已经做成的部分（不用重做）

1. **PCIe0 完全正常**：PHY 37 条表写入 → 链路训练 → `ltssm=0x51`、`link up=1` → 枚举出根端口 `1cf2:2205` 和端点 **`14c3:790a`**，BAR0/2/4 分配成功。
2. **PCIe1 的控制器初始化能跑通**：`sysctrl CFG1 clear/set`、`pinctrl select`、`PHY init skipped（共享 0x15204000 PHY）`、`sysctrl CFG enable` 全部通过。这是加了 `112-pinctrl-pcie.patch` 之后才做到的。
3. **pinctrl 已能给 port1 引脚做 mux**（这是 port1 之前一访问就挂死的根因：引脚没 mux 到 PCIe 功能，寄存器块不译码，AXI 直接挂）。
4. **mt76 方向已纠正**：曾经写过一个「把 0x790a 当主设备」的补丁（`101-mt7916-790a-as-main.patch`），**已删除**。上游的 ID 分工是正确的：7906 = 主设备、790a = hif2。
5. **校准数据**：`mt7916_eeprom.bin`（4096 B）已放到 `/lib/firmware/mediatek/`，mt76 默认按这个名字加载。
6. ZWRT 本身可跑：EPON 默认、自愈链、SSH（dropbear 接受 `auth_none`）、自愈确认日志。

---

## 4. 当前的唯一卡点

**port1 在 `setup_rc` 的 trigger-training 段硬挂死（AXI hang，无 panic）。**

串口最后的输出是：
```
zx279133-pcie 15202000.pcie: setup_rc: link width/speed
zx279133-pcie 15202000.pcie: setup_rc: RC bars/busnum
zx279133-pcie 15202000.pcie: setup_rc: iatu detect
zx279133-pcie 15202000.pcie: setup_rc: trigger training
<hang>
```
即挂在这段（`pcie-zx279133.c` 里 `dev_info "setup_rc: trigger training"` 之后）：
```c
writel(0x00000000, pcie->dbi + ZX_DBI_BAR0);
writel(readl(pcie->dbi + ZX_DBI_MISC_CONTROL_1) | BIT(0), ...);
writew(0x0604, pcie->dbi + ZX_DBI_CLASS_CODE);
writel(readl(pcie->dbi + ZX_DBI_GEN2_CTRL) | 0x00020000, ...);
writel(readl(pcie->dbi + ZX_DBI_GEN3_RELATED_OFF) & ~0x00010000, ...);
msleep(10);
writel(0xff52ff52, pcie->dbi + ZX_DBI_ERR_COR_MASK);
writel(readl(pcie->dbi + ZX_DBI_COHERENCY_CTRL) & ~0x000000ff, ...);
msleep(100);
writel(readl(pcie->dbi + ZX_DBI_MISC_CONTROL_1) & ~BIT(0), ...);
```

驱动里已经给这 10 个操作逐个加了 `dev_info("trig N: ...")` 打点（镜像 r10 里含），但 r10 那次启动因为 env 问题静默，**没拿到是哪一步挂的**。

### 4.1 最可能的原因（有原厂寄存器对照，不是猜）

原厂 port1 是 **Gen1 ×1**，我们的代码却按 Gen2 ×2 配置它：

| DBI 偏移 | 原厂 port0 | 原厂 port1 | 当前驱动 |
| --- | --- | --- | --- |
| `0x10` BAR0 | `0x20000000` | `0x30000000` | 写 `0` |
| `0x3c` INT_LINE | `0x2011E` | `0x2011F` | 未设 |
| `0xa0` LINK_CTRL2 | `0x10002` (Gen2) | `0x10001` (Gen1) | 未设 |
| `0x154` ERR_COR_MASK | `0x7F527F52` | `0x7F52` | 写 `0xff52ff52` |
| `0x708` PORT_FORCE | `0x400004` | `0x400004` | 同 |
| `0x710` PORT_LINK_CTRL | `0x10120` | `0x10120` | 写 `0x10120` |
| `0x80c` GEN2_CTRL | `0x101FF` | `0x1FF`（无 target speed 位） | 无条件 `\|=0x20000` |
| `0x890` GEN3_RELATED | `0x2001` | `0x2001` | `&=~0x10000` |
| `0x8a8` | `0xC002261` | `0xC002261` | — |
| `0x8bc` MISC_CONTROL_1 | `0xBFF40`（bit0=0） | `0xBFF40` | `\|=1` 再 `&=~1` |
| `0x8c4` COHERENCY | `0x40064200` | `0x40064200` | `&=~0xff` |

其它已核实的原厂值（全段 dump 可直接对照）：
- CSR：`0x15203100 = 0x1`（**port1 链路是 up 的**）、`0x15203108 = 0x51`
- TOPCRM：`0x10e1003c = 0x73`（时钟 gate，两 port 共用 bit0/1）、`0x10e10060 = 0xFFF`（复位全释放）、`0x10e10070 = 0x1333`、`0x10e10074 = 0x3`
- spimode strap：`0x600060 = 0xC0000`（port0）、`0x60006c = 0x3000000`（port1）。**注意：我们的 ZWRT 里 `0x60006c` 是 0**（u-boot 只配了 port0），所以驱动必须先写 strap 再访问 port1 寄存器
- sysctrl：`0x10e00040 = 0x3`（CFG0）、`0x10e00048 = 0x1`（CFG1）
- pad 配置：`0x10e20058 = 0x228628A2`、`0x10e2006c = 0x228A2890`、`0x10e20070 = 0x228A28A2`
- 原厂两个口 PHY 共用 `0x15204000`；`Msi` 窗口 = `0x10e00004`（4 KB），`Sys` = `0x10e00000`

---

## 5. 第二个坑（会让你误判成内核问题）：u-boot env

**现象**：镜像刷进 flash、`zmt cmp` 也校验一致，但启动后串口在 `Starting kernel ...` 之后完全静默，然后板子回到原厂。同一镜像有时能打印、有时不能。

**原因**：这台 u-boot（2021.01）**不接受**我们用 Python 工具（`g7615v2_mk_env.py`）裸写到 `mtd1+0x280000` 的 env，会回落默认 env。默认 env 没有 `console=ttyAMA0` 和 `earlycon=pl011,0x10d0d000`，内核就没有任何输出。

**唯一可靠的 env 写法**：在**运行中的 ZWRT** 里用 `fw_setenv`（即 `/usr/sbin/zwrt-boot-zwrt`、`zwrt-boot-stock` 这些脚本）写。这样写的 env 才被 u-boot 接受，串口日志才正常。

**待办**：把 `g7615v2_mk_env.py` 改成与 u-boot 兼容的格式（大概率是冗余拷贝的标志位/CRC 细节），或者在镜像里预置一个「首次启动自己 fw_setenv 布链」的 uci-defaults。否则每次迭代都得先想办法进一次 ZWRT。

**另注**：原厂系统启动后会把 kernel2 改写成它自己的一个 ~7.5 MB kernel-only FIT（OpenWrt sysupgrade 也会产生这种 FIT）。所以每次「回原厂」都可能让我们的 initramfs 镜像失效，需要重刷。刷之前先读 `kernel2` 头 512 字节比对 md5，别假设还在。

---

## 6. 刷机与调试工具（Windows 侧，`D:\workbuddy\ont\`）

| 工具 | 用途 |
| --- | --- |
| `zmt` | MTD 读写工具（原厂 `/bin/nand` 会拒写）。**只信 `zmt cmp`；`zmt read` 的回读 md5 不可信（有 bug）** |
| `sshexec.py` | SSH 到 ZWRT（auth_none），`python sshexec.py --timeout N "cmd"` |
| `tn.py` / `t2.py` | telnet 到原厂，`t2.py --cmdfile cXX.txt --out rXX.txt` 批量跑命令 |
| `ttl_boot.py` | 串口抓启动日志：`python ttl_boot.py --seconds 130 --log d:\workbuddy\ont\x.log` |
| `recover.py` | 自动等原厂 telnet 起来 → 写 env → 重启 → 等 ZWRT SSH |
| `zxpcidbg.ko` | 用户态 PCIe 寄存器调试模块（areas：`csr/csr2/phy/dbi/dbi2/cfg/sys/spi/spi2/top/pcu/mem`，命令 `map/r/w/o/m/p/g/l`），接口 `/sys/kernel/debug/zxpcidbg/ctl`。源码 `D:\workbuddy\zwrt-g7615v2\port\tools\g7615v2\zxpcidbg\`，用 `scripts/build_zxpcidbg.sh` 交叉编译（需内核已 build 完成，否则 modpost 报错） |
| `xfer.py 8000` | PC 侧 HTTP 服务（设备 `wget` 下载镜像/脚本） |
| `putrecv.py --port 9000` | 原厂 `curl -T -` 上传回 PC |
| `tftpd.py` | 最小 TFTP 服务（想绕过 flash 直接内存启动时用，env 生效后才有效） |

已备好的镜像：`r4.itb`（仅 port0，能启动）、`r9.itb`（port1 能跑到 trigger-training）、`r10.itb`（r9 + trigger 段 10 个打点）、`st.itb`、`zwrt.itb`（= r10，给 TFTP 用）

---

## 6.5 2026-12-03 凌晨追加：另一个 agent 的进展 + 我的补充

### 它做成了什么（已验证）
1. **spimode strap 提前到最前面**（`phase: spimode 0x3000000` 出现在 reset/CFG 之前）。这是对的，
   OEM 里 port1 的 `0x60006c = 0x03000000`，而我们的 ZWRT 冷启动时是 0。
2. 新增 DT 属性 `target-speed`（板级 DTS 里 `target-speed = <1>`），驱动按它决定 Gen1/Gen2。
3. 新增 `235-pci-zx279133-kconfig.patch`；把 `irqs_set` 里 MSI 地址按 domain 分流
   （port0 → `0x10e00000`，port1 → `0x10e00004`，与 OEM 实测一致）。
4. 串口实测把 port1 从「第一次读 DBI 就死」推进到能跑完
   `pinctrl select → spimode → CFG clear → PHY skipped → CFG enable`，
   然后卡在 **`zx279133_pcie_irqs_set()`**（r11，`r11_boot.log`）。
   更早的 r10（`r10_real.log`）里 port1 是走到 `setup_rc: trig 1: bar0` 才死。

### 我这次补的（r12，`D:\workbuddy\ont\r12.itb`，已按 OEM 值对齐）
| # | 问题 | 改法 |
| --- | --- | --- |
| 1 | r11 对 port1 动的是 `CFG0` bit1，会扰动正在跑的 port0 | port0 只写 `CFG0`(bits0\|1=0x3)，port1 只写 `CFG1`(bit0=0x1) |
| 2 | port1 的 BAR0 被跳过/写 0 | 两个口都写自己的窗口基址（OEM：0x2000_0000 / 0x3000_0000） |
| 3 | port1 被强行配 Gen2 | 仅 `target_speed != 1` 时才置 GEN2 位（OEM port1 `0x80C = 0x1FF`） |
| 4 | `ERR_COR_MASK` 两口同值 | port0 `0x7F527F52`、port1 `0x7F52` |
| 5 | `irqs_set` 无打点 | 加 `irq 1..5` 打点 + 打印 `msi_cap` 实际值 |

### 新的阻塞（比代码更麻烦，先解决它）
从 22:56 断电重启之后，**任何镜像刷进 kernel2 都启动静默**（串口只有 u-boot 输出，
5015 字节，内核一个字都不打），包括 22:35 明明打过 19KB 日志的 **同一份 r11.itb**
（重刷后 `zmt cmp` 仍然 `CMP_OK`）。所以这不是镜像/编译问题，而是 **u-boot env 状态漂移**：

- 之前能用的是 `env_tftp.bin` 写在 `mtd1+0x280000`（`D:\workbuddy\ont\env_tftp.bin`，md5 `853d28fb…`）；
- 现在写同样的文件、同样 `CMP_OK`，却不生效了；
- 单纯"复现"已经不可靠 → **必须以第 1 步（拿到可控 env）为先决条件**。

**下次开工的正确顺序**：
1. 先让设备跑起 ZWRT（用 sysupgrade 持久化镜像，或任何已知能启动的组合），
2. 进 ZWRT 后立刻用 `fw_setenv`/`zwrt-boot-zwrt` 布链（这是唯一被 u-boot 认可的写法），
3. 之后所有迭代都走 **TFTP 内存启动**（不写 flash），避免再被 env/flash 状态拖住。
4. 再回到 port1：重点看 `irqs_set` 的 `irq 2a: msi_cap=0x…`（OEM 两口都是 `0xDA7005`）
   和 port1 走到哪一步停。

### OEM MSI 参考值（新增实测）
| 偏移 | port0 (0x1f000000) | port1 (0x1f400000) |
| --- | --- | --- |
| `0x50` MSI_CAP | `0xDA7005` | `0xDA7005` |
| `0x54` MSI_ADDR | `0x10E00000` | **`0x10E00004`** |
| `0x58` MSI_DATA | `0x0` | `0x0` |
| `0x5C` MSI_CTRL | `0x1` | `0x1` |
| `0xB0` | — | `0x11` |

---

### 6.6 2026-12-03 凌晨续：链式启动打通 + port1 挂点收敛到"DBI 读"

**1. u-boot 环境/启动链已按 zte133-flash 参考做对，且实测有效**

参考 https://github.com/traceless/zte133-flash ：
- env 在 u-boot 分区绝对偏移 `0x280000`，**128 KiB 单副本**；`[0:4]` = **小端 CRC32**，覆盖后 `0x1FFFC` 字节；数据 `key=value\0`，双 NUL 结束（我们生成的文件全部符合，已用脚本验证）；
- 该 u-boot **不支持 `||`**，只能用 `;` 顺序执行；
- 正式链（实测能引导我们的 FIT）：

```
zwrt_once=setenv bootargs console=ttyAMA0,115200n8 mem=512M earlycon=pl011,0x10d0d000 loglevel=7; \
          mtd read spi-nand0 0x88000000 0x4700000 0x1000000; \
          bootm 0x88000000#config-1; echo ZWRT_BOOTM_FAILED; zxboot
```

生成器：`scripts/mk_chain_env.py` → `D:\workbuddy\ont\env_chain.bin`

**注意**：`zwrt_once` 若照旧带 `setenv bootcmd zxboot; saveenv`（撤防），则只有"刷 env 后的第一次启动"会走我们的镜像；
现在的 `env_chain` **不撤防**，每次重启都重试，失败会打印 `ZWRT_BOOTM_FAILED` 再落 `zxboot`。

**2. 实测结论（`b7.log`，19,677 字节，r12 + env_chain）**

| 端口 | 结果 |
| --- | --- |
| port0 | 全通：`irq 2a: msi_cap=0x00807005` → trig 1..8 → `link up (ltssm=0x51)` → **`pci 0000:01:00.0 [14c3:790a]` 枚举成功** |
| port1 | `pinctrl select (ok)` → `spimode 0x3000000` → `CFG clear/enable (domain 1)` → `irq 1: sysctrl msi_off=0x4` → **挂在 `irq 2: dbi msi_cap read`（即第一次读 0x1f400050）** |

即：**port1 的 DBI 窗口（0x1f400000）在这台机器上还没被使能，任何访问都会 AXI 挂死**。
这解释了更早 r10 的 `trig 1: bar0` 挂死（同一块地址的写）。

**3. 已排除**

- 不是 iATU / inbound（原厂 inbound 也是空的；port0 同样没配 inbound 却能跑）
- 不是 MSI 地址（原厂 port1 MSI=`0x10E00004`，我们的 `msi_off=0x4` 一致）
- 不是 spimode（已提前写入 `0x03000000`，日志可见）
- 不是 pinctrl mux（已 `ok`，且 port1 的 CSR/状态读到过）
- 不是 TOPCRM 时钟 gate（原厂与我们的 `0x10e1003c` 都是 `0x73`；`0x60` 我们是 `0x2FFF`，原厂 `0xFFF`，只多不少）

**4. 下一步（断电后立即执行，脚本已备好）**

1. 用能启动的 `r7.itb` + `env_chain.bin` 起系统；
2. `insmod zxpcidbg.ko`（已加 `pin`/`pcu` 区域）；
3. 跑 `D:\workbuddy\ont\regcmp.sh`：逐项对比 `top`(0x00..0x7c)、`sys`(0x00..0x50)、`pin`(0x58..0x90) 与原厂值
   —— 重点看 `pin` 的 pad 配置（原厂 `0x6c=0x228A2890`、`0x70=0x228A28A2`）：若 ZWRT 不同，很可能就是 port1 DBI 不译码的原因；
4. 若 pad 一致 → 测 `dbi2` 的可读性（`echo map dbi2; echo "r dbi2 0x50"`），确认是"窗口未使能"还是"驱动前序动作破坏"；
5. 按结论改驱动（可能需要给 port1 单独走一遍 TOP/Sys 使能序列，或按原厂写 pad cfg）。

**必备现场**：设备必须断电重上电才能恢复到可访问状态（本机硬挂死会连看门狗一起带走）。

---

### 6.7 2026-12-03 凌晨 · 重大突破：u-boot 命令行 + TFTP 内存启动

**1. u-boot 串口输入是通的（关键转折）**

之前判断"串口只能输出"只适用于 Linux（PL011 驱动 deferred）。**u-boot 阶段 115200 双向可用**：
在 `bootdelay=1` 窗口内灌字符即可中断，出现 `=>` 提示符。已实测：

```
=> setenv bootcmd zxboot
=> saveenv
=> printenv bootcmd      → bootcmd=zxboot
```

这意味着**永远可以从 u-boot 救场**：`setenv`/`saveenv`/`tftpboot`/`bootm`/`nand`/`mtd` 全部可用。
**安全网已布置**：`bootcmd=zxboot`，所以上电默认回原厂，不会再陷入"上电就挂死"的死循环。

**2. TFTP 内存启动已跑通（不碰 flash）**

PC 侧用 `tftpy`（`D:\workbuddy\ont\tftp_srv.py D:\workbuddy\ont`，UDP 69，实测约 1.2 MiB/s）：

```
=> setenv ipaddr 192.168.1.1
=> setenv serverip 192.168.1.200
=> setenv bootargs console=ttyAMA0,115200n8 mem=512M earlycon=pl011,0x10d0d000 loglevel=7
=> tftpboot 0x88000000 safe.itb          → Bytes transferred = 15792732
=> bootm 0x88000000#config-1             → ZWRT initramfs 起来，SSH 可用
```

配套脚本（都已验证）：
- `ub_grab.py` —— 一边灌键一边 telnet 重启，自动抓到 `=>` 提示符
- `ub_cmd.py` —— 按行发送 u-boot 命令并收集输出
- `cycle.py` —— 全自动：抓 u-boot → TFTP 装载 → bootm → 等 SSH
- `cap_only.py` / `run_capture.py` —— 纯串口抓取（不抢 COM4）

**3. port1 挂点结论升级：不是 DBI，是整个寄存器块**

在安全镜像（pcie1 禁用）里从用户态逐块读：
- `map csr2`（0x15202000）→ 读 `0x1100` **直接挂死**
- `map dbi2`（0x1f400000）→ 读 `0x50` 挂死

也就是说 **PCIe1 控制器所在的时钟/电源域没有打开**，与我们的驱动逻辑无关（驱动根本没碰 port1）。

**4. 已排除的假设（全部实测）**

| 假设 | 做法 | 结果 |
| --- | --- | --- |
| pad 配置不对 | 写 `0x10e2006c = 0x228a2890`（原厂值） | 写入成功，DBI 读仍挂 |
| TOP 门控/复位 | `0x3c=0x73`、`0x60=0xFFF` 均与原厂一致 | 一致 |
| TOP 0x0c / 0x38 差异 | 写成原厂 `0x06711277` / `0x33f1f77f` | 仍挂 |
| SYS CFG1 差异 | 写 `0x48 = 0x1` | 回读仍 `0x3`（bit1 不可清），且仍挂 |
| spimode 未设 | `0x60006c |= 0x03000000` | 仍挂 |
| PHY 独立寄存器组 | 原厂 `0x15204400..0x152045f0` 全 0 | 不存在第二组 PHY |

**5. 下一步（下次开工直接做）**

宽扫描对比，找出 PCIe1 的时钟/电源使能位：
- OEM 侧：`0x10e00000..0x10e00060`、`0x10e10170`（boot_ctrl）、`0x14f00000..0x3c`、`0x10d00000..0x3c`
  —— 脚本已备：`D:\workbuddy\ont\c128.txt`
- ZWRT 侧：同地址（port1 自身块不可读，其它都能读）
- 差异点位 → 在驱动里于任何 port1 访问之前补写 → 重编 → `cycle.py` 全自动验证

**当前设备状态**：RAM 里跑着安全镜像，因探测挂在 csr2 读而挂死；**断电上电即回原厂**（`bootcmd=zxboot`）。

---

## 7. 下一步（按顺序做，别跳）

### 第 1 步：恢复 env 控制权（最优先，否则寸步难行）
二选一：
- **A**：给 `g7615v2_mk_env.py` 补上 u-boot 认可的冗余 env 格式（对比 `fw_setenv` 写出来的内容，找差异）
- **B**：想办法进一次 ZWRT（用 `zwrt-boot-zwrt` 那条已知可用的路），进去后立刻用 `fw_setenv` 布一条 TFTP/内存启动链，后续迭代全部走内存，不再写 flash

### 第 2 步：拿到 trigger 段挂在哪一步
刷 `r10.itb`（含 `trig 1..8` 打点）并保证 env 生效，串口会直接告诉你是 `trig N` 之后挂的。

### 第 3 步：按原厂值改 port1
- port1 用 **Gen1**：不要 `GEN2_CTRL |= 0x20000`；`LINK_CTRL2` 设 `0x10001`
- `ERR_COR_MASK` port1 写 `0x7F52`（port0 才是 `0x7F527F52`）
- `INT_LINE` port1 = `0x2011F`
- `BAR0` 写该口 MEM 窗口基址（port0 `0x20000000` / port1 `0x30000000`），不要写 0
- 写任何 port1 寄存器**之前**先把 `0x60006c`（spimode strap）置 `0x03000000`
- GEN2_CTRL/GEN3_RELATED/MISC_CONTROL_1/COHERENCY 这些，port1 若不必要就跳过（原厂值已给出）

### 第 4 步：验证 port1 链路
```bash
# ZWRT 下
echo map csr2 > /sys/kernel/debug/zxpcidbg/ctl
echo "r csr2 0x1100" > /sys/kernel/debug/zxpcidbg/ctl; cat /sys/kernel/debug/zxpcidbg/ctl   # 期望 0x1
echo "r csr2 0x1108" > /sys/kernel/debug/zxpcidbg/ctl; cat /sys/kernel/debug/zxpcidbg/ctl   # 期望 0x51
```
链路 up 后应枚举出 `0001:01:00.0` = **`14c3:7906`**。

### 第 5 步：让 mt76 正常 probe
- 确认 `kmod-mt7915e`、`mt7916_{rom_patch,wa,wm}.bin`、`mt7916_eeprom.bin` 都在
- 模块顺序由 `etc/modules.d/10-zwrt-wifi` 保证
- 上游 ID 分工不要改：`7906` 主、`790a` hif2
- 期望：dmesg 出现 `mt7915e 0001:01:00.0: enabling device` → firmware 加载 → `ieee80211 phy0`，`/sys/class/ieee80211/` 有 phy0/phy1

### 第 6 步：收到镜像里
- `config-7.3` 保持 `CONFIG_PCIE_ZX279133=y`、`pcie0`/`pcie1` 都 `okay`
- 把调试打点（`trig N`、`phase:`、`setup_rc:`）降级为 `dev_dbg`
- 重新生成 `out/g7615v2-support.patch`，更新 `port/docs/VERIFY_G7615V2.md`

---

## 8. 血泪教训（别重复）

1. **不要整体替换 `110-pinctrl` 为 G100S 版本** —— 会破坏 UART/NAND 引脚 mux，表现为「内核一点输出都没有」，极难查。只用 `112` 那个外科补丁。
2. **不要信 `zmt read` 的回读校验** —— 它和 `zmt cmp` 结果会不一致，用 `cmp`。
3. **不要用 Python 工具裸写 env 就以为生效** —— u-boot 会拒绝（见第 5 节）。
4. **不要写「790a 当主设备」的补丁** —— 已删除，方向错误。7906 才是主设备。
5. **port1 寄存器访问顺序**：先 pinctrl mux（`112` 补丁 + DTS 的 `pinctrl-0`）→ 再 spimode strap → 再动 CSR/DBI。顺序错了直接 AXI 挂死。
6. **每次挂死都要断电**：硬挂死会连看门狗一起带走（本次实测 4 分钟无响应）。断电后自动回原厂，原厂启动会改写 kernel2，务必重刷前先比对。
7. **保留 TOPCRM 访问限制**：驱动曾 ioremap `0x10e10000` 当 "top" 区，把时钟/复位控制器挤成 `-EBUSY` 导致整机 24 秒挂死。现在驱动已删掉这段，**不要再加回来**；需要读 gate/reset 用 `zxpcidbg` 的 `top` 区。
8. **复位位是 active-low**：`top+0x60` bit6 = 1 才是「已出复位」（原厂 `0xFFF`）。只置位、绝不回读清零。

---

## 9. 判断"做完了"的标准

- [ ] `/sys/bus/pci/devices/` 同时有 `0000:01:00.0`（790a）和 `0001:01:00.0`（7906）
- [ ] `dmesg | grep mt7915e` 无 "Timeout for initializing firmware" / 无 hang
- [ ] `/sys/class/ieee80211/` 出现 phy0（DBDC 可能 phy0+phy1）
- [ ] `iw dev` 能看到 wlan0/wlan1
- [ ] `hostapd` 能起、`iw list` 有 2.4G/5G 频段与信道
- [ ] 冷启动（断电重上电）后自动复现，不依赖手工 insmod
- [ ] 镜像里 `pcie0`/`pcie1` 都启用，且调试 printk 已清理