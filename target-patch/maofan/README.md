# MaoFan 首页补丁

`zwrt-homepage.patch` 是从 `sy3tem/ZWRT-CI` 的
`target-patch/zwrt/maofan/zte-telemetry.patch`（2026-12-24，commit 24587f3）
里摘出的**首页部分**，相对 MaoFan v1.3.2：

- 4 个等宽顶部 KPI 卡片；上下行合并成一张「实时速率」双行卡片
- 「光路状态」从上网信息行移到顶部 KPI 卡片
- 去掉速率卡的「WAN 实际接收/发送速率」说明
- 「路由器」文案改成「网关」

ZWRT 的 PON 页面（ZTE PON toast / FTTR 提示 / NPU 默认开关 / zte-pon CSS）没有带过来；
里面的 ZTE 专用遥测（`zte-ponctl`、ZTE NPU）也没带，MF 用的是 Airoha PON。

`Scripts/Packages.sh` 在克隆并复制 MaoFan 四包后，用 `patch -p1` 在
`package/maofan/` 下应用这份补丁。
