# UWE5621DS WiFi 调优记录（M302A / S905L3B，Armbian 27.02 内核 6.18.71-ophub）

目标：降低 ping 抖动（当前 avg ~48-53ms / max 400-513ms），尽量提高吞吐（当前 up 45.8 / down 41.3 Mbit/s，AP 协商 540Mbit/s）。
方法：每次只改一个变量；改完 reboot，确认 WiFi 恢复后跑 bench-round.sh。

## 查证结论（源码/内核）
- irq_type（uwe5621_bsp_sdio 模块参数，默认 -1）：0=GPIO 外部中断；1=inband SDIO 中断；2=polling。
  参数仅在取 1 或 2 时覆盖编译默认（本内核编译默认 CONFIG_SDIO_INBAND_POLLING=polling）。
  编译默认顺序：CONFIG_SDIO_INBAND_INT > CONFIG_SDIO_INBAND_POLLING > 外部 GPIO；若开启 CONFIG_WCN_PARSE_DTS，
  则 DTS 属性 data-irq → inband、rx-polling → polling、否则 GPIO。
- polling 参数：rx_poll_us=20000 空闲轮询间隔（每 20ms 查一次 RX FIFO → 延迟量化）；有数据后前
  rx_busy_poll_n=200 次空轮询用 rx_busy_poll_us=500us（快速路径）；rx_refuse_* 是 CP 拒绝 RX 读时的
  恢复机制（先普通重读 rx_refuse_plain_n=4 次×200us，再 crafted read=claim+transfer3+abort，开销大）。
- inband IRQ 生效条件：host 有 MMC_CAP_SDIO_IRQ（DTB mmc@70000 加 cap-sdio-irq）+ irq_type=1；
  sdio_claim_irq 失败则驱动报错。内核 meson-gx-mmc 已内置 SDIO IRQ 支持（/proc/kallsyms 有
  meson_mmc_enable_sdio_irq；mainline 066ecde 及后续修复 + ophub fastpath 62a25cd7d）。
- amlogic,dram-access-quirk 会限制 rx xfer max 1536 / tx 65536→xfer_max、busy_poll=0、refuse_mode=0，
  且 ophub #3727 明确 fastpath 只对“无 quirk”的 host 生效 → 不要加该属性。
- 固件侧 sdio_config irq:[inband] 在 irq_type!=0（含 polling）时本来就是 inband，切 1 不改变固件配置。

## 各轮结果
（每轮：改动 → 上传/下载 Mbit/s+重传 → ping avg/max/丢包 → dmesg 关键行）


## 实测轮次（2026-12-30）
### 重要环境事实
- 5G/2.4G 频段漂移：每次重启盒子可能连到 2.4G ch1(270Mbit/s) 或 5G ch44(540Mbit/s)。
  所有对比数据必须锁定 BSSID 42:A0:3B:70:15:60（5G）测，否则不可比。
- AP 会"挂起"客户端 MAC：硬重启后同一 MAC 重连，关联能成功但 4-way 握手数据帧被 AP 丢弃
  （rx_delta=0）。换一个随机克隆 MAC 立刻恢复。疑似 AP 端 stale client 表。
  已把连接 profile 的 cloned-mac-address 设为 random，重启后若连不上就 nmcli con up 换新 MAC。
- inband IRQ 实验（cap-sdio-irq + irq_type=1）：sdio_claim_irq 成功但 CP 从不拉 DAT1
  （inband 状态下总线空闲、CP FIFO 有数据、DAT1 保持高电平；流量下采样偶尔低电平=数据位）。
  clk-gate pinctrl 改为默认态（时钟常开）也无效。与 ophub 作者结论一致（"CP inband int never arrives"）。
  结论：该固件（uwe5623_marlin3E_ott）+meson-gx 组合下 inband 不可用，只能 polling。
- 关省电两途径都破坏关联握手（任何频段）：sprdwl_ng disable_powersave=1（驱动忽略 EVENT_PWR_DOWN）、
  ini power_save_switch=0（wifi_56630001_3ant.ini，CRLF 行尾注意）。已恢复原状。
  结论：固件强制需要 PS 状态机，100-300ms 级 ping 尖峰（~40% 包）大概率是 PS 唤醒周期，无法消除。

### 基准对比表（5G ch44，锁定 BSSID ...60，iperf3 60s，ping 100×0.2s）
| 轮次 | 配置 | 上传 Mbit/s(Retr) | 下载 Mbit/s | ping box→host avg/max/loss | ping host→box avg/max/loss |
|---|---|---|---|---|---|
| 父基线(07:56) | 默认 | 45.8 (25) | 41.3 | ~48-53/400-513 | 48.1/403.6/0% |
| baseline-5g-default | 默认 | 42.9 (19) | 41.8 | 48.6/519.9/1% | 54.2/424.5/0% |
| r2-poll2000-5g | rx_poll_us=2000 | 43.0 (21) | 41.7 | 41.4/512.3/1% | 37.1/306.5/0% |
| r2-poll2000-5g-spoof | rx_poll_us=2000 | 43.2 (18) | 41.5 | 48.4/510.8/1% | 45.9/405.0/0% |

（r2 两次 ping 差异较大，avg 37-48 波动；吞吐一致。rx_poll_us=2000 对比默认：
吞吐无变化，ping 平均略降 0-8ms，max 无改善；代价是空闲时 500 次/秒空轮询占总线。）

### 未完成
- rx_busy_poll_n=800 轮（扩大 500us 忙轮询窗口到 400ms，覆盖 200ms ping 周期）已部署 modprobe
  （options uwe5621_bsp_sdio sdio_host=d0070000.mmc rx_busy_poll_n=800）但重启后盒子失联，
  未能验证。盒子恢复后需：换随机 MAC 重连 5G → 跑 bench-round.sh r4-busy800。

## 最终方案与结果（2026-12-30 ~10:30）

### 保留的改动
1. **DTB/uEnv.txt**：回到原始 `meson-gxl-s905l3b-m302a-v2-uwe5621.dtb`（无 cap-sdio-irq，
   inband 不可用已证实）。备份：/boot/uEnv.txt.bak-tuning-r1/r1b/r2/r3；/boot/dtb/amlogic/
   meson-gxl-s905l3b-m302a-v2-uwe5621-sdioirq*.dtb 留在原位未启用。
2. **模块参数** /etc/modprobe.d/uwe5621ds.conf：
   `options uwe5621_bsp_sdio sdio_host=d0070000.mmc rx_busy_poll_n=800`
   `options sprdwl_ng force_awake=1`
   rx_busy_poll_n=800：忙轮询窗口 400ms@500us，覆盖 200ms ping 周期（p50 22.8→~3ms 的关键）。
   rx_poll_us 保持默认 20000（空闲低开销）。
3. **重建的 sprdwl_ng.ko**（本地源码 uwe5621ds-armbian-driver + 两个补丁，见 main.c / cmdevt.c）：
   a) 新增 .ndo_siocdevprivate 转发 → 修复 6.18 内核下 SIOCDEVPRIVATE 私有 ioctl 通道
      （SETSUSPENDMODE 可用，旧驱动此通道在 6.18 已死）。
   b) 新增模块参数 force_awake（0644）：拒绝固件睡眠请求的 ACK。
   原模块备份：sprdwl_ng.ko.orig-tuning（ophub 原版）与 .orig-tuning2。
   构建环境注意：盒子上 DKMS 头文件用 gcc15 标志（已注释 headers Makefile 1062 行
   `-fmin-function-alignment`，备份 Makefile.orig-tuning）；modpost 二进制 glibc 不兼容
   （备份 modpost.broken-glibc）；CONFIG_MODVERSIONS=n，手工写 .mod.c（含 vermagic、
   this_module 段）+ ld -r 链接。重建步骤脚本在盒子 /home/omo/wifi-drv/。
4. **省电关闭**：/usr/local/sbin/setsuspend（C 源码 /tmp/setsuspend.c，发送私有 ioctl
   SIOCDEVPRIVATE+4 "SETSUSPENDMODE 0"）+ /usr/local/sbin/uwe5621ds-ps-off.sh 循环
   （每 60s 重发，防大流量后效果衰减）+ /etc/systemd/system/uwe5621ds-ps-off.service（enable）。
5. **NM profile zZ**：802-11-wireless.band=a、bssid=42:A0:3B:70:15:60（锁 5G ch44）、
   cloned-mac-address=random。原因：AP 会在客户端硬重启后"挂起"其 MAC（关联成功但
   4-way 握手数据帧被丢弃，rx_delta=0），换随机 MAC 立即恢复。

### 最终数据（5G ch44 锁 BSSID，60s iperf3 + 100×ping0.2s）
| 指标 | 原始基线 | 最终配置 |
|---|---|---|
| TCP 上行 | 42.9-45.8 Mbit/s (19-25 retr) | **46.0-46.2** (20-23) |
| TCP 下行 | 41.3-41.8 | 41.3-42.1 |
| ping p50 | 22.8 ms | **2.7-3.0 ms** |
| ping p75 | 104 ms | 4.6 ms（稳态）/ 92-99（刚跑完大流量） |
| ping avg | 46-54 ms | ~40（含大流量后测） |
| ping max | 424-613 ms | 105-506 ms |
| 丢包 | 0-1% | 0-1% |

### 结论
- 有效：rx_busy_poll_n=800（p50 22.8→3ms，关键收益）；重建驱动+SETSUSPENDMODE 0
  （稳态 p75 104→4.6ms、max 600→105-224ms）；锁 5G BSSID（避免 2.4G 频段漂移导致
  吞吐对半砍）。
- 无效/副作用：rx_poll_us=2000（吞吐无变化、ping 平均仅-0~8ms、空闲 500 次/秒空轮询）；
  disable_powersave=1 与 ini power_save_switch=0（都导致任何频段握手无数据帧）；
  inband IRQ（cap-sdio-irq + irq_type=1，CP 从不拉 DAT1）；force_awake（单独无可见差异，
  保留作保险）。
- 残余 ~10% ping 在 ~104ms（固件 PS 唤醒周期/AP DTIM 缓冲，主机侧无法根除），
  大流量刚结束时 ~25% 在 100-400ms（60s 内随重发 SETSUSPENDMODE 恢复）。
- 吞吐天花板 ~46/41 Mbit/s：SDIO/AP 侧限制（SDR104@100MHz + 拒绝恢复 + PS），
  与驱动参数无关；ophub issue #3727 的 400+ Mbit/s 是 G12A+不同 AP 环境。

### 回退方法
- 全部回退原驱动：cp sprdwl_ng.ko.orig-tuning → sprdwl_ng.ko（同目录，见上）+ reboot；
  删除 /etc/modprobe.d/uwe5621ds.conf 里 rx_busy_poll_n/force_awake 行；
  systemctl disable uwe5621ds-ps-off.service。
- 回退 DTB：uEnv.txt FDT 行改回 meson-gxl-s905l3b-m302a-v2.dtb（原版 v2，无 uwe 修复
  pwrseq）或保持 uwe5621 版。
- NM：nmcli con mod zZ 802-11-wireless.bssid "" 802-11-wireless.band ""
  802-11-wireless.cloned-mac-address permanent。
- 盒子失联时的救命路径：物理断电重启；若同 MAC 连不上，nmcli con mod zZ
  802-11-wireless.cloned-mac-address random && nmcli con up zZ。

### 未验证的后续方向（如继续）
- OOB 外部 GPIO 中断（lead 建议）：DT /wifi 节点 sdio-ext-int-gpio=GPIOX_10(89)+
  irq_type=0（本驱动 CONFIG_WCN_PARSE_DTS 已编译在内）。但 RX 拾取延迟已被 busy800
  解决，且 ~104ms 尾巴是固件 PS 侧问题，GPIO 中断预计不会消除尾巴。

## 第二轮：PS 尖峰深挖（2026-12-30 11:20-12:10，目标 p95≤15ms）
### 已走的路与证据
1. NL80211 标准关省电（iw set power_save off / NM powersave=2）：
   驱动实现 set_power_mgmt → 固件命令 SPRDWL_SET_PS_STATE(0/1)。
   干净状态下 iw off 无害且 p75 略好（4.5→3.8），但 ~10%@104ms 尾巴不变。
   语义疑似"设 PS 档位"而非开关；值 0/1 都未消除尾巴。
2. SETSUSPENDMODE 0（屏幕亮）每 60s 重发：与完全不发对比 3×100 包分布无差异
   （p50 3.2-4.3 / p90 106 / p95 107-110），对尾巴是安慰剂 → 服务已 disable。
3. force_awake=1（拒绝固件睡眠 ACK）：发现随时间累积的副作用——开机加载后
   约 1 小时，固件进入深睡态（0.2s ping p50 40、1s ping 几乎全 100-170ms），
   疑为"固件已告知 AP 睡眠但驱动不许真睡"→AP 持续缓冲。已从 modprobe 移除。
4. ini power_save_switch：=0 断握手（任何频段）；=1 与 =2 行为一致
   （尾巴同为 ~10%@104-105ms，1s 间隔同为 ~103ms）。已恢复 =2（原值）。
5. UL keepalive（盒子每 20ms ping 网关）：尾巴不变（~10%@105ms）。
6. 快 ping（20ms 间隔）尾巴也不消失（p90 62-127 波动）——固件微睡不以流量完全阻止。
7. 连接命令（WIFI_CMD_CONNECT）无 U-APSD/listen-interval/PS 字段——主机侧无协商面。
8. 大流量（60s iperf）刚结束时尾巴临时加重（~25-30% 在 100-400ms），
   约 60s 后恢复 ~10%——与 re-association 无关（同连接内自恢复）。

### 结论
~10% 的 ~104ms 尖峰 = 固件内部 PS 唤醒周期（DTIM 对齐），主机侧所有控制面
（NL80211、SETSUSPENDMODE、睡眠 ACK、ini 开关、流量）均无法消除；p95≤15ms
目标在此固件下不可达成。最优可达成配置 = 最终配置（见下）：
- 稳态：p50 2.7-3.6ms、p75 4.5-9ms、~10%@104ms（个别 150-300ms）、max<400；
- 大流量刚结束 60s 内：~25-30% 在 100-400ms。

### 最终验收（5G ch44 锁 BSSID，60s iperf + 100 ping×2）
上行 44.2 / 下行 43.5 Mbit/s（≥40/38 ✓）；bench 内 ping p50 3.55/avg 46-47
（iperf 后测，尾巴 30%）；空闲 60s 后 p50 2.74/p75 4.50/p90 104/p95 104。

### 最终保留配置（与第一轮报告一致，加一处修订）
- 修订：force_awake=1 从 modprobe.d 移除（证实有害）；ps-off 服务 disable（证实无效）。
- /etc/modprobe.d/uwe5621ds.conf：sdio_host=d0070000.mmc + rx_busy_poll_n=800。
- sprdwl_ng.ko：保留重编译版（ndo_siocdevprivate 回移 + force_awake 参数默认 0，
  默认行为与 stock 一致；回退用 sprdwl_ng.ko.orig-tuning）。
- ini：power_save_switch=2（原值；备份 .bak-ps2 / .bak-tuning）。
- NM zZ：band=a、bssid=42:A0:3B:70:15:60（锁 5G）、cloned-mac-address=permanent
  （真实 MAC）、powersave=0。若重启后同 MAC 握手失败（AP 挂起），临时
  nmcli con mod zZ 802-11-wireless.cloned-mac-address random && nmcli con up zZ。

## 第三轮：2.4G 广播/ARP 丢失驱动根治（2026-12-31）
### 根因
Marlin3E 固件每次关联后清掉 WIFI_CMD_NOTIFY_IP_ACQUIRED 登记的 IP，并丢弃广播/组播帧
直到主机重发通知。原驱动在两个时机发通知：NETDEV_UP inetaddr 事件（main.c，直接发命令，
notifier 上下文有风险）与连接上报（cfg80211.c sprdwl_report_connection→sprdwl_renotify_ipv4）。
2.4G 下固件在关联完成后异步清理，把这两个时机都冲掉 → 广播/ARP 全丢（5G 时序恰好正常）。

### 补丁（3 个文件，均基于我此前两个补丁之上）
- unisocwifi/sprdwl.h：struct sprdwl_vif 增加 `struct delayed_work ipv4_renotify_dwork;`
  + 声明 sprdwl_init_ipv4_renotify / sprdwl_schedule_ipv4_renotify。
- unisocwifi/cfg80211.c：
  * `sprdwl_ipv4_renotify_work`（delayed work，调 sprdwl_renotify_ipv4——后者只排队
    SPRDWL_WORK_NOTIFY_IP 到驱动自有 workqueue，不直接发命令）；
  * `sprdwl_init_ipv4_renotify`（INIT_DELAYED_WORK）/ `sprdwl_schedule_ipv4_renotify`
    （mod_delayed_work(system_wq, 500ms)，SPRDWL_IPV4_RENOTIFY_DELAY_MS=500）；
  * sprdwl_report_connection 成功路径：renotify 后追加 schedule（覆盖关联后固件清理的窗口）。
- unisocwifi/main.c：
  * vif 创建处（sprdwl_add_iface 内）INIT；
  * sprdwl_inetaddr_event NETDEV_UP：保留原直接通知，追加 schedule（不新增 notifier 内的命令发送）；
  * sprdwl_uninit（ndo_uninit）：cancel_delayed_work_sync。
设计要点：delayed work 只做 rcu 读+排队，真正的固件命令仍在驱动 workqueue 上发；
IP 在关联前已配好 → NETDEV_UP 通知被固件清理 → 500ms 后补发修复；
IP 在关联后才配（DHCP）→ NETDEV_UP 通知本身在清理之后，直接生效；roam 场景由 report_connection 覆盖。

### 构建（沿用第三轮流程）
盒子 /home/omo/wifi-drv/uwe5621ds-armbian-driver：上传 3 个文件 → make（对象重建，
modpost 仍按预期失败）→ /tmp/fixmodo.py（读 .sprdwl_ng.mod.o.cmd 生成编译命令，
含 -DMODULE + KBUILD_MODNAME 修正）→ sh /tmp/modocmd.sh → ld -r -T module.lds →
installko.sh 安装。新模块备份链：sprdwl_ng.ko.orig-tuning3（本轮安装前的工作版）/
.orig-tuning2（第一轮 ioctl 版）/ .orig-tuning（ophub 原版）。

### 验证（2.4G，band=bg，全程无盒子侧手工操作）
- 开机 #2（09:54 自动连 2.4G ch1）：主机动态 ARP 自动解析成功（无需静态 ARP/手工通知），
  首轮 ping 因 2.4G 拥塞+PS 唤醒偏慢（~2-3s 内 ARP 完成），随后 ping 5/5、TCP22 通。
- 开机 #3（09:56 自动连 2.4G）：清 ARP 后 ping 5/5 一次通过、TCP22 通。连续 ≥2 次 reboot 通过。
- 5G（band=a，BSSID ...60 ch44）：动态 ARP 正常、ping 5/5、TCP22 通。
- 对比：修复前该场景 ARP 永久失败（零广播帧），仅手工 ip addr del/add 触发 NETDEV_UP 才能恢复。

### 收尾
- zZ profile 已恢复：band/bssid 空（双频自动）、powersave=0（default）、cloned-mac=permanent。
- 备注：AP 会在盒子硬重启后短暂"挂起"刚断开的真实 MAC（关联成功但握手数据帧被丢），
  症状为重启后 WiFi 连不上（no-secrets 误报）；等待数分钟至半小时自愈，或临时
  nmcli con mod zZ 802-11-wireless.cloned-mac-address random && nmcli con up zZ 自救。

---

## 固件升级：W23.03.2 解决 ~100ms 尖峰与运行退化（2026-12-31 下午）

### 背景数据（旧固件 W21.10.3，3 分钟双向 ping，900×0.2s，5G ch44）
- 刚开机：主机→盒子 p50 3.34 / p75 4.28 / p90 82.4 / p95 105 / max 108 ms，≥100ms 8.7%；
  盒子→主机 p50 4.05 / p75 7.75 / p95 204 / max 616 ms，≥100ms 17.0%；丢包 0+2。
- 运行 3 小时 18 分：主机→盒子 p50 4.36 / p75 106 / p95 396 / max 432 ms，≥100ms 36.3%；
  盒子→主机 p50 4.00 / p75 100 / p95 307 / max 507 ms，≥100ms 25.3%；丢包 1+1。
- 结论：主机侧调优压不掉 ~100ms 尖峰，且随 uptime 退化（与固件内部省电状态相关）。

### 固件版本对比（wcnmodem.bin，同一 Marlin3E 芯片 `uwe5623_marlin3E_ott`）
| 来源 | 格式 | 大小 | Platform Version | 备注 |
|---|---|---|---|---|
| 盒子原固件 / hanjiang2022 / 30395597 | WCNM | 813056 | MARLIN3E_TRUNK_W21.10.3 | 2021，原问题版本 |
| 盒子 uwe5622/wcnmodem-38222.bin | WCNM | 1753088 | MARLIN3E_20A_W21.03.3 | 更旧 |
| armbian/uwe5622、KryptonLee、NullYing .hex | WCNM | 1779712 | MARLIN3E_20A_W20.18.4 | 更旧 |
| khadas / senevo | WCNM | 815616 | MARLIN3E_20A_W21.36.3 | 更旧 |
| atdx/wifi-uwe5621-devmfc | WCNM | 830976 | MARLIN3E_20A_W22.47.2 | 更旧 |
| **CoreELEC/uwe5621ds BSP/fw/wcnmodem.bin** | **WCNE** | **831488** | **MARLIN3E_20A_W23.03.2** | 2023-01-17，最新；also uwe5631-aml、oe-alliance |
| CoreELEC wcnmodem_usb.bin | WCNE | 836096 | MARLIN3E_TRUNK_W21.44.5 | USB 接口版，不适用 |

- 扫描了 10+ 个 UWE5621 相关仓库，W23.03.2 是最新版本。
- 盒子 uwe5622/wcnmodem.bin 是 Marlin3 lite（sc2355）固件，不是本芯片。

### 安装与验证
- 备份原固件：`/lib/firmware/uwe5621ds/wcnmodem.bin.bak-2103`（md5 35f143a6…）；主机备份
  `target-backup/fw-compare/box-now-wcnmodem-W23.03.2.bin`（新固件 md5 f8f3ae27fc47d137f74844237c16c5e5）。
- 驱动无需改动：`wcn_boot.c` 的 `marlin_firmware_write` 有 WCNE 分支；dmesg：
  `imagepack is WCNE type`、`combin_img 4 ... successful`、
  `WCN_VER:Platform Version:MARLIN3E_20A_W23.03.2~Project Version:uwe5623_marlin3E_ott~01-17-2023 13:32:44~`、
  `then marlin download finished and run ok`。
- 重启 #1（13:00，自动连 2.4G ch1，真实 MAC/IP .12）：
  - 主机→盒子：0 丢包，min 1.61 / p50 3.43 / p75 4.92 / p90 7.55 / p95 9.73 / p99 16.9 / max 28.0 ms，≥100ms 0；
  - 盒子→主机：0 丢包，min 2.21 / p50 4.62 / p75 6.36 / p90 8.41 / p95 10.4 / p99 17.1 / max 39.4 ms，≥100ms 0；
  - 2.4G 动态 ARP 解析正常（无静态 ARP）、TCP22 通（补丁 0003 仍有效）。
- 5G（band=a 临时）：30s 150 包 min 1.95 / avg 3.62 / max 6.28 ms；ARP/ping/TCP22 正常。
- 恢复双频自动 / powersave default / cloned-mac permanent；重启 #2 自动连 5G ch44：
  150 包 p50 5.39 / p95 6.40 / p99 7.03 / max 7.42 ms，0 丢包，TCP22 通。
- 回退：`cp /lib/firmware/uwe5621ds/wcnmodem.bin.bak-2103 /lib/firmware/uwe5621ds/wcnmodem.bin && reboot`。
- 长期退化观察：后台 fw-monitor（30min / 1h / 2h / 3h 各一次 3 分钟双向 ping）结果见下。

### 长期退化观察结果（fw-monitor，每检查点 900 包 × 0.2s 双向）
- 13:31 断电（Power cycle）验证 W23.03.2：eth0 约 6 秒恢复、uwe5621ds.service active、dmesg
  WCNE 4 镜像加载成功 / W23.03.2、WiFi 自动连 2.4G ch1（真实 MAC/IP .12）、动态 ARP 正常、
  TCP22 通；30s ping（150 包）p50 3.61 / p95 9.65 / max 16.0 ms，≥100ms 0。
- 13:37（30min，断电后 uptime ~8min）：主机→盒子 p50 3.72 / p95 11.0 / max 63.7 ms，≥100ms 0；
  盒子→主机 p50 5.03 / p95 11.9 / max 28.5 ms，≥100ms 0。
- 14:07（60min，uptime ~37min）：主机→盒子 p50 3.57 / p95 8.27 / max 109.0 ms，≥100ms 1/900；
  盒子→主机 p50 4.47 / p95 9.45 / max 29.0 ms，≥100ms 0。
- 15:07（120min）：主机→盒子 p50 3.46 / p95 8.56 / max 62.5 ms，≥100ms 0；
  盒子→主机 p50 4.54 / p95 10.0 / max 60.3 ms，≥100ms 0。
- 16:07（180min，uptime ~2h40）：主机→盒子 p50 3.32 / p95 8.05 / max 54.9 ms，≥100ms 0；
  盒子→主机 p50 4.25 / p95 9.55 / max 41.9 ms，≥100ms 0。
- 结论：旧固件 3 小时后 ≥100ms 25–36%、p95 300–400ms；新固件 W23.03.2 连续 3 小时无退化
  （4500 个包中仅 1 个 ≥100ms，p95 8–12ms）。盒子全程工作在 2.4G ch1（双频自动）。
