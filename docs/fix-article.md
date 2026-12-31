# 中兴 B860AV3.2-M / B860AV3.1-M2（S905L3B）刷 Armbian 后 UWE5621DS WiFi 热重启失效的排查与修复（附 DT 根治）

> 本项目源码/脚本/DTB/补丁已开源：https://github.com/eng316/s905l3b-uwe5621ds-wifi
>
> 实测机顶盒：中兴 B860AV3.2-M / B860AV3.1-M2（Amlogic S905L3B/GXLX2，WiFi 芯片 UNISOC UWE5621DS）
> 系统：使用 `s905l3b-m302a` 的 Armbian 镜像（DTB：`meson-gxl-s905l3b-m302a-v2.dtb`）
> 说明：机顶盒为中兴 B860AV3.2-M / B860AV3.1-M2（S905L3），但系统沿用 `s905l3b-m302a` 的 Armbian 镜像，
> 所以下文的 DTB 文件名与部分路径仍带 m302a 字样，这是正常的。
>
> 系统版本：Armbian 27.02.0（Debian 12 bookworm），内核 6.18.71-ophub
> 问题：断电冷启动 WiFi 正常；普通 `reboot` 热重启后 WiFi 驱动加载失败，必须拔电才能恢复

---

## 一、问题现象

- 断电冷启动后，加载 UWE5621DS 驱动（`uwe5621_bsp_sdio` + `sprdwl_ng`），`wlan0` 正常出现，5GHz 连接稳定。
- 普通 `reboot` 热重启后再次加载驱动，出现两类失败：
  1. `check_cp_ready` 一直读到 `sync val:0xf0f0f0f2`，永远到不了完成态；
  2. 更常见的是驱动进入“卡 dump”状态，日志无限刷屏：

```text
sdiohal err:sdio pt read fail ret:-19
sdiohal err:sdiohal_sdio_pt_read line 424 dump happened
```

- 只有彻底断电（拔电源约 10 秒）再上电才能恢复。

---

## 二、排查过程

### 1. 升级内核无效

先把内核从 6.18.54 原地升级到 6.18.71-ophub，驱动为 ophub 内核自带的 `uwe5621_bsp_sdio` / `sprdwl_ng`。现象依旧：冷启动正常、热重启必挂。说明这是板级供电/复位时序问题，不是驱动版本问题。

### 2. 逆向安卓原厂固件

从安卓原厂线刷包（中兴 B860AV3.2-M / B860AV3.1-M2，S905L3，同款 UWE5621DS）里解出厂商 DTB 与内核（Linux 4.9.113），发现厂商的做法：

- 厂商 DTB 有专门的 `/wifi` 节点：

```dts
wifi {
    compatible = "amlogic, aml_wifi";
    status = "okay";
    interrupt_pin = <&gpio GPIOX_10 GPIO_ACTIVE_HIGH>;  /* GPIO 89 */
    power_on_pin   = <&gpio GPIOX_9  GPIO_ACTIVE_HIGH>;  /* GPIO 88 */
    pinctrl-0 = <&wifi_32k_pins>;                        /* pwm_e 输出 32.768kHz */
    pwm_config = <&wifi_pwm_conf>;
};
```

- 内核内置 `amlogic, aml_wifi` 驱动，创建 `/dev/wifi_power` 设备，通过 ioctl 做上下电：

```text
WIFI_POWER_UP: 断电 -> 约 200ms -> 上电 -> 200ms -> sdio_reinit()
WIFI_POWER_DOWN: 断电
```

- UWE 驱动通过 `extern_wifi_set_enable()` 直接控制该 GPIO：`extern_wifi_set_enable(0)` → 延时 100ms → `extern_wifi_set_enable(1)`。
- 厂商的 `sdio_reinit()` 是**卡级**重初始化（对已注册卡做电源循环 + mmc 核心重初始化），不解除/重新绑定 SDIO 主机。

也就是说：**安卓每次重启都会真正给 WiFi 模块断电复位，所以不存在热重启问题。**

### 3. 对比 mainline DTB：复位脚用错了

当前盒子用的是 `meson-gxl-s905l3b-m302a-v2.dtb`，其 `sdio-pwrseq` 节点：

```dts
/* Realtek RTL8189FTV SDIO WiFi */
&sdio_pwrseq {
    reset-gpios = <&gpio GPIOX_12 GPIO_ACTIVE_LOW>;  /* GPIO 91 */
};
```

而 `meson-gxl-s905l3b-m302a.dtb`（非 v2）用的是 `GPIOX_6`（GPIO 85）。也就是说 v2 DTB 的复位脚是写给 **RTL8189FTV** 的，并不是 UWE5621DS 的脚。mainline 驱动的 `aml_wifi_stub` 把“wifi 使能”直接绑定到这个 `sdio-pwrseq` 的 `reset-gpios` 上，于是整个复位链路都作用在错误的脚上。

### 4. GPIO 实测定位

盒子上用 libgpiod 逐个测试候选脚（拉低 3 秒看 WiFi 是否掉线）：

| 候选脚 | 依据 | 结果 |
|---|---|---|
| GPIO 88（GPIOX_9） | 安卓 DTB 的 power_on_pin | 拉高 3 秒，WiFi 无任何反应 → 不是本机供电脚 |
| GPIO 85（GPIOX_6） | m302a 非 v2 DTB 的复位脚 | **拉低 3 秒 WiFi 立刻断流**（SDIO 读 0xff），释放后恢复 → 就是它 |

结论：**本机 UWE5621DS 的电源/复位使能脚是 GPIOX_6（gpiochip1 第 85 线），低电平断电、高电平上电。**

### 5. 源码级根因

结合驱动源码（`unisocwcn/`）与 mmc 核心代码，完整根因链如下：

**（1）`ret:-19` 不是总线错误，而是驱动自己锁存的状态**

`sdiohal_main.c` 的读路径：

```c
int sdiohal_sdio_pt_read(unsigned char *src, unsigned int datalen)
{
    struct sdiohal_data_t *p_data = sdiohal_get_data();
    ...
    if (unlikely(p_data->card_dump_flag == true)) {
        sdiohal_err("%s line %d dump happened\n", __func__, __LINE__);
        return -ENODEV;          /* -19 的唯一来源 */
    }
    ...
    ret = sdio_readsb(p_data->sdio_func[FUNC_1], src, ...);
}
```

`check_cp_ready()` 失败一次后，`wcn_boot.c` 调用 `sprdwcn_bus_set_carddump_status(true)` 把 `card_dump_flag` 置位，此后所有 packet 模式读写无条件返回 `-ENODEV`，RX 轮询线程无限刷屏 `-19`。mmc 核心根本不会返回 -ENODEV（只会 -ENOMEDIUM/-EILSEQ/-ETIMEDOUT/-EIO 等），所以 **-19 出现必然说明已进入 dump 闩锁态**。

**（2）旧日志里的 `0xf0f0f0f2` 是什么**

`uwe5621_glb.h` 中 `0xf0f0f0f2 = SYNC_CALI_WRITE_DONE`，表示**固件已下载并跑起来了，但 CP 卡在校准/RF 初始化阶段**，永远到不了 `0xF0F0F0FF`（SYNC_ALL_FINISHED）。这说明问题不在 SDIO 传输，而在模块上电/复位时序：热重启后模块电源域没有真正复位。

**（3）驱动自带的复位不够用**

- 驱动加载时只有 `marlin_chip_en()` 里一个 **100ms 的 EN 脉冲**（先拉低 100ms 再拉高）；
- `aml_wifi_stub` 的 `sdio_reinit()` 走 `mmc_hw_reset`，但 stub 把 `mmc_power_off/power_save_host` 都换成了 no-op，实际能否翻转 GPIO 取决于 DTB 的 pwrseq 配置。

对一个热重启后仍在跑旧固件的 CP 来说，100ms 脉冲不足以复位；厂商代码注释里也明确承认暖重启后 “chip can't reset cache and power state”。

**（4）只重绑 SDIO 主机救不回来**

`unbind/bind d0070000.mmc` 能让卡重新 probe（清掉 `card_dump_flag` 闩锁），但 `marlin_dev` 的电源状态机（`power_state`、`first_power_on_flag`、`wcn_open_status`）还是脏的，后续任何 `start_marlin` 都不会再走“上电 + 下载固件”分支。结果是：模块已被 GPIO 复位到 ROM 等固件，主机却不下载固件 → 再次失败 → 再次闩锁。

所以恢复的必要条件有两个：**彻底卸载驱动重建状态机 + 用正确 GPIO 给模块真正断电复位**。

---

## 三、解决方案

### 方案 A：加载脚本（不依赖 DTB，先落地）

开机自启服务 `uwe5621ds.service` 调用 `/usr/local/sbin/uwe5621ds-load.sh`，在加载驱动前：

1. GPIO85 拉低 6 秒（彻底放电）；
2. 拉高 1 秒并等 2 秒（保持 32k 时钟，让芯片完成 ROM 启动）；
3. 重新绑定 SDIO 主机 `d0070000.mmc`（重新枚举卡）；
4. 依次 `modprobe uwe5621_bsp_sdio`、`modprobe sprdwl_ng`；
5. 等待 `wlan0` 出现。

完整脚本（含防 boot-loop 的 attempting 标记）：

```sh
#!/bin/sh
# Load the UWE5621DS WiFi driver with a boot-loop guard.
set -u

STATE_DIR=/var/lib/uwe5621ds
MARKER="$STATE_DIR/attempting"
TAG=uwe5621ds
PWR_CHIP=gpiochip1
PWR_LINE=85
MMC_DRV_DIR=/sys/bus/platform/drivers/meson-gx-mmc
MMC_DEV=d0070000.mmc

log() { logger -t "$TAG" "$*" 2>/dev/null || true; }
klog() { echo "$TAG: $*" > /dev/kmsg 2>/dev/null || true; }
mkdir -p "$STATE_DIR" 2>/dev/null || true

if [ -d /sys/class/net/wlan0 ]; then
    rm -f "$MARKER"
    log "wlan0 already present, nothing to do"
    exit 0
fi
if [ -e "$MARKER" ]; then
    log "previous boot load attempt did not complete; skipping (remove $MARKER to retry)"
    exit 0
fi
touch "$MARKER"
sync

klog "step1: power off 6s (gpio85 low)"
if [ -e /dev/gpiochip1 ] && command -v gpioset >/dev/null 2>&1; then
    timeout 10 gpioset --mode=time --sec=6 "$PWR_CHIP" "$PWR_LINE=0" 2>/dev/null || true
fi
klog "step2: power on (gpio85 high 1s), wait 2s for ROM boot with 32k clock"
timeout 4 gpioset --mode=time --sec=1 "$PWR_CHIP" "$PWR_LINE=1" 2>/dev/null || true
sleep 2

klog "step3: re-enumerate SDIO host"
if [ -d "$MMC_DRV_DIR" ] && [ -e "$MMC_DRV_DIR/$MMC_DEV" ]; then
    echo "$MMC_DEV" > "$MMC_DRV_DIR/unbind" 2>/dev/null || true
    sleep 1
    echo "$MMC_DEV" > "$MMC_DRV_DIR/bind" 2>/dev/null || true
    sleep 2
fi

klog "step4: modprobe uwe5621_bsp_sdio"
if ! /sbin/modprobe uwe5621_bsp_sdio; then
    log "modprobe uwe5621_bsp_sdio failed; boot-loop guard marker kept"
    klog "FAIL: modprobe bsp"
    exit 1
fi
sleep 1
klog "step5: modprobe sprdwl_ng"
if ! /sbin/modprobe sprdwl_ng; then
    log "modprobe sprdwl_ng failed; boot-loop guard marker kept"
    klog "FAIL: modprobe sprdwl"
    exit 1
fi

klog "step6: wait wlan0"
i=0
while [ "$i" -lt 30 ]; do
    [ -d /sys/class/net/wlan0 ] && break
    sleep 1
    i=$((i + 1))
done

if [ -d /sys/class/net/wlan0 ]; then
    rm -f "$MARKER"
    sync
    log "wlan0 ready"
    klog "OK: wlan0 ready"
    exit 0
fi

log "driver loaded but wlan0 not found; boot-loop guard marker kept"
klog "FAIL: wlan0 not found"
exit 1
```

配套 systemd 服务（延迟 10 秒、放在 ssh 之后，避免开机早期 probe 竞态）：

```ini
[Unit]
Description=Load UWE5621DS WiFi driver (boot-loop guarded)
After=local-fs.target systemd-udev-settle.service ssh.service
ConditionPathExists=/usr/local/sbin/uwe5621ds-load.sh

[Service]
Type=oneshot
ExecStartPre=/bin/sleep 10
ExecStart=/usr/local/sbin/uwe5621ds-load.sh
TimeoutStartSec=60
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
```

```sh
sudo systemctl enable uwe5621ds
```

### 方案 B：DT 修正（内核级根治）

把 `m302a-v2.dtb` 的 `sdio-pwrseq` 复位脚改回 UWE5621DS 的正确脚，并补上参考时序：

```dts
sdio-pwrseq {
    compatible = "mmc-pwrseq-simple";
    reset-gpios = <&gpio GPIOX_6 GPIO_ACTIVE_LOW>;   /* 85，原来错误地指向 GPIOX_12 */
    clocks = <&wifi32k>;
    clock-names = "ext_clock";
    post-power-on-delay-ms = <1000>;
    power-off-delay-us = <10000>;
};
```

操作（注意先备份原文件）：

```sh
# 1) 反编译
dtc -I dtb -O dts -o m302a-v2.dts meson-gxl-s905l3b-m302a-v2.dtb
# 2) 按上面修改 sdio-pwrseq 节点后重新编译
dtc -I dts -O dtb -o meson-gxl-s905l3b-m302a-v2-uwe5621.dtb m302a-v2.dts
# 3) 拷贝并切换 FDT
sudo cp meson-gxl-s905l3b-m302a-v2-uwe5621.dtb /boot/dtb/amlogic/
sudo cp /boot/uEnv.txt /boot/uEnv.txt.bak
sudo sed -i 's#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb#' /boot/uEnv.txt
sudo reboot
```

改完后 `gpioinfo` 可见复位脚归属正确：

```text
line  85: unnamed  "reset"  output  active-low [used]   ← pwrseq 已接管 GPIOX_6
line  91: unnamed  unused   input   active-high          ← 原来的错误脚已释放
```

启动日志（关键片段）：

```text
[ 2.496] meson-gx-mmc d0070000.mmc: allocated mmc-pwrseq
[ 3.599] mmc0: new UHS-I speed SDR104 SDIO card at address 8800
[33.016] aml_wifi_stub: bound wifi_en to sdio-pwrseq reset-gpios
[33.016] aml_wifi_stub: power off: reset asserted
[33.116] aml_wifi_stub: power on: reset deasserted
[34.118] WCN: then marlin download finished and run ok
[34.379] uwe5621ds: OK: wlan0 ready
```

A + B 同时保留：DT 修正让内核/驱动原生走正确时序，脚本作双保险（也兼容未改 DTB 的情况）。

---

## 四、验证结果

| 场景 | 结果 |
|---|---|
| 断电冷启动 | ✅ 服务自启、wlan0 自动恢复 |
| 普通 `reboot` 热重启 ×2 | ✅ 自动恢复 |
| sysrq 热重启 ×1 | ✅ 自动恢复 |
| 新 DTB 连续 3 次开机 | ✅ 全部成功 |

WiFi 连接 5GHz（ch44 / 5220 MHz / 540 Mbit/s），`ping` 网关正常，无 `attempting` 残留标记。

顺带一提性能参考：mainline 驱动是 SDIO polling 模式（`sdiohal_parse_dt ... irq type:polling`），实测 TCP 吞吐约 45 Mbit/s（上行）/ 39 Mbit/s（下行）、延迟抖动偏大；进一步的抖动/吞吐调优（inband IRQ 尝试、polling 参数、重编驱动、关省电）见**第五节**。

---

## 五、进阶调优：抖动与吞吐

修好“重启起不来”之后，进一步做延迟/吞吐调优。基线（5G ch44，协商 540 Mbit/s）：TCP 上行约 43–46 Mbit/s、下行约 41 Mbit/s；ping 中位数 ~23ms、稳态 p75 ~104ms、最大 400–600ms。

### 5.1 先排除两条“理想路线”

**（1）inband SDIO 中断：不可行。** 给 `mmc@70000` 加 `cap-sdio-irq` + 模块参数 `irq_type=1` 后，`sdio_claim_irq` 能成功，但固件从不拉 DAT1（inband 状态下总线空闲、CP FIFO 有数据、DAT1 恒高；把 clk-gate pinctrl 改为默认态让时钟常开也无效）。与 ophub 源码注释“CP inband int never arrives”一致。结论：这套固件（uwe5623_marlin3E_ott）+ meson-gx 组合只能用 polling。

**（2）启动参数关省电：会破坏握手。** `sprdwl_ng disable_powersave=1` 和 ini 里 `power_save_switch=0` 两条路都会让任何频段的 4-way 握手收不到数据帧（固件强制依赖 PS 状态机）。**运行时**发 `SETSUSPENDMODE 0` 私有 ioctl 才行。

> 由此也定位了尖峰来源：约 10% 的 ping 包出现 100–500ms 尖峰，是固件省电唤醒周期造成的，主机侧无法根除；大流量刚结束时更明显，约 60 秒内自愈。

### 5.2 有效改动

**① 模块参数（保留的唯一有效项）** `/etc/modprobe.d/uwe5621ds.conf`：

```text
options uwe5621_bsp_sdio sdio_host=d0070000.mmc rx_busy_poll_n=800
```

`rx_busy_poll_n=800`：RX 轮询模式下，有数据后前 800 次空轮询用 `rx_busy_poll_us=500us` 快速路径（忙窗口 400ms，正好覆盖 200ms 的 ping 周期）。`rx_poll_us` 保持默认 20000，避免空闲时 500 次/秒的空轮询占总线。

> 二轮深挖后**移除**了早前加的 `sprdwl_ng force_awake=1`：它有害且随时间累积——开机约 1 小时后固件进入深睡（0.2s 间隔 ping 的 p50 升到 40ms、1s 间隔几乎全 100–170ms），疑似“固件已通知 AP 要睡、驱动却不许真睡 → AP 持续缓冲”。该参数保留在重编模块里但默认 0（不启用）。

**② 重编 sprdwl_ng.ko（补丁）**

- 补丁 1：实现 `ndo_siocdevprivate` 转发。6.18 内核把 `SIOCDEVPRIVATE` 私有 ioctl 全改走该通道，旧驱动此路已死，`SETSUSPENDMODE` 发不到驱动；
- 补丁 2：新增 `force_awake` 模块参数（实验用，最终默认不启用，见上）。

盒子上没有 `/lib/modules/$(uname -r)/build`，重编时需要绕几个坑（记录在此，方便后来者）：

- 用盒子上 `/boot/config-6.18.71-ophub` 做 `.config`，先 `make modules_prepare`（生成 `modpost` 与 `Module.symvers`，即所谓“modpost 是关键”的产物）；
- headers 的 gcc15 编译标志、`modpost` 二进制 glibc 版本不兼容等坑，可用「手工写 `.mod.c`（vermagic/this_module）+ `ld -r` 链接、`MODVERSIONS=n`」绕过；
- 只编 `drivers/net/wireless/uwe5622` 两个 `.ko`，编译前后都备份原模块（`sprdwl_ng.ko.orig-tuning*`）。

**③ 运行时关省电：验证为安慰剂，已弃用。** 小工具 `/usr/local/sbin/setsuspend` 发 `SETSUSPENDMODE 0` 私有 ioctl，配套 systemd 单元每 60 秒重发——开/关各 3×100 包对照，对 104ms 尾巴的分布无任何差异，服务已 disable（文件留作实验用）。这也说明尾巴不是驱动层面能压住的。

**④ NetworkManager 两个 workaround**（与本机 AP 行为有关）：

```sh
# 频繁硬重启会让 AP“挂起”旧 MAC：关联成功但握手数据帧被丢。
# 日常使用真实 MAC 即可；只有反复重启测试时才临时用随机克隆 MAC，测完改回：
#   nmcli connection modify zZ 802-11-wireless.cloned-mac-address random && nmcli connection up zZ
#   nmcli connection modify zZ 802-11-wireless.cloned-mac-address ""   # 恢复真实 MAC
# 双频同名 SSID 重启后会漂到 2.4G。日常使用保持双频自动即可；只有做对比测试或必须用 5G 时才锁定：
# nmcli connection modify zZ 802-11-wireless.band a
# nmcli connection modify zZ 802-11-wireless.bssid 42:A0:3B:70:15:60
```

### 5.3 调优结果（5G ch44，锁 BSSID，iperf3 60s + ping 100×0.2s）

| 指标 | 调优前 | 最终 |
|---|---|---|
| ping p50 | ~23 ms | **2.74 ms** |
| ping p75 | 104 ms | **4.5 ms** |
| ping p90 / p95 | — | 104 ms（~10% 尖峰） |
| ping 最大 | 424–613 ms | <400 ms（大流量后 ~30% 落在 100–400ms，约 60s 恢复） |
| TCP 上行 | 42.9–45.8 Mbit/s | **44.2 Mbit/s** |
| TCP 下行 | 41.3–41.8 Mbit/s | **43.5 Mbit/s** |

约 90% 的 ping 在 1–9ms（比日常 8–15ms 的预期更好），但 ~10% 的包落在约 104ms，大流量刚结束时短暂恶化后自愈。

### 5.4 二轮深挖：为什么 104ms 尖峰消不掉

针对残留尖峰又验证了 8 条路径（全部记录在案）：

1. `force_awake=1`：有害（1 小时后深睡恶化），已移除；
2. `iw dev wlan0 set power_save off` / NM `powersave=2`：驱动有实现（`set_power_mgmt → SPRDWL_SET_PS_STATE`），干净状态下无害、p75 略好（4.5→3.8ms），但 104ms 尾巴不变——语义疑似“设 PS 档位”而非开关；
3. `SETSUSPENDMODE 0` 每 60s 重发：安慰剂（开/关对照分布无差异），已弃用；
4. ini `power_save_switch`：`=0` 断握手；`=1` 与 `=2` 行为完全一致（尾巴同为 ~10%@104ms），保留原值 2；
5. UL keepalive（20ms）与高频快 ping：都压不住微睡（固件不因流量放弃睡眠）；
6. `WIFI_CMD_CONNECT` 无 U-APSD / listen-interval / PS 字段——主机侧无协商面；
7. inband IRQ、OOB GPIO 等中断路线：前者实测固件不拉 DAT1，后者预期不影响 PS 侧，均不可行/无收益；
8. 大流量后尾巴暂时加重（~25–30% 落在 100–400ms），同一连接内约 60 秒自恢复（与重关联无关）。

**结论**：~10% 的 104ms 尖峰是固件内部的省电唤醒周期（与 AP 的 DTIM 对齐），主机侧控制面已穷尽。若要绝对 p95≤15ms，只剩两条路：

1. **AP 侧（最可能根治）**：进路由器后台把 **DTIM 间隔调到最小（如 1）**、**关闭 WMM APSD / 省电相关选项**；如果路由器固件可换（如 OpenWrt），对 UWE5621 的 PS 兼容性通常更好。104ms 周期是“固件按 DTIM 睡了又醒”的产物，AP 侧改了 DTIM/APSD 后该尖峰很可能直接消失。
2. **应用层容忍**：保活 + 对偶发 100ms 不敏感（游戏/串流通常无感）。

> 附：盒子上最终保留的配置只有两个有效项——`options uwe5621_bsp_sdio sdio_host=d0070000.mmc rx_busy_poll_n=800` 和重编 `sprdwl_ng.ko`（私有 ioctl 回移补丁）。其余调优项（`force_awake`、`SETSUSPENDMODE` 定时重发、ini 省电三档、NL80211 关省电等）经实测或无效或有害，均已移除/弃用。

### 5.5 遗留问题

- 重启偶发卡死在开机 mmc 重枚举环节（低概率，与本调优无关），物理断电 10 秒即可恢复；
- 频繁硬重启会让 AP 挂起旧 MAC（关联成功但握手无数据帧），日常用真实 MAC；被挂起时临时换随机克隆 MAC 自救（见 5.2 ④）。

### 5.6 后续修复：2.4G 下 ARP 广播丢失（固件 IP 通知竞态）

热重启问题解决后，又发现一个怪现象：盒子连 **2.4G** 时，其它有线机器 `ssh 192.168.3.12` 连不上，而连 5G 时正常。抓包发现 2.4G 下主机发出的 ARP 广播请求（`who-has 192.168.3.12`）**根本到不了盒子的 wlan0**（盒子收到的广播/组播帧为 0），但单播（静态 ARP 后）正常；`power_save=off`、`SETSUSPENDMODE 0` 都无效，5G 完全正常。

根因在驱动源码 `unisocwifi/cfg80211.c` 的注释里写得很明白：

> Marlin3E CP2 每次关联都会清掉 `WIFI_CMD_NOTIFY_IP_ACQUIRED` 登记的 IP，并丢弃收到的广播帧，直到主机重新通知。

驱动原本在分配 IPv4 时（`inetaddr` 的 `NETDEV_UP`）和连接上报时（`sprdwl_report_connection` → `sprdwl_renotify_ipv4`）发送通知；但 2.4G 下固件在关联完成后**异步清理**，把通知冲掉了（5G 时序恰好没踩中）。验证：2.4G 已连接状态下手工执行 `ip addr del 192.168.3.12/24 dev wlan0; ip addr add 192.168.3.12/24 dev wlan0` 触发一次 `NETDEV_UP` → 通知重发，主机不设静态 ARP 立刻 ARP 成功、ping 3/3、22 端口通。

**修复**（驱动补丁 `0003-sprdwl_ng-ipv4-renotify-delay.patch`）：在 `struct sprdwl_vif` 增加一个 `delayed_work`，在连接成功和 `NETDEV_UP` 通知后再**延迟 500ms 重发一次** IP 通知（`mod_delayed_work(system_wq, …, msecs_to_jiffies(500))`），覆盖固件关联后异步清理的时间窗；`ndo_uninit` 里 `cancel_delayed_work_sync` 防悬空。重编 `sprdwl_ng.ko` 后，2.4G 连续重启（开机自动连 2.4G、不做任何手工操作）主机的动态 ARP 都能自动解析成功、SSH 正常，5G 也正常。

（另：该 AP 在盒子硬重启后会短暂“挂起”刚断开的真实 MAC，表现为关联成功但握手数据帧被丢；等几分钟自愈，或临时用随机克隆 MAC 重连。）

### 5.7 固件升级：换掉旧固件，~100ms 尖峰与“越跑越抖”一起消失

即使主机侧调优到最好（p50 2.7–4ms），旧固件下仍有约 10% 的 ~104ms 尖峰；而且连续运行 3 小时后会明显退化——同样 3 分钟双向 ping（900 包 × 0.2s，5G ch44）：

| 阶段 | 主机→盒子 p75 / p95 / ≥100ms | 盒子→主机 p75 / p95 / ≥100ms |
|---|---|---|
| 刚开机 | 4.28 / 105 ms / 8.7% | 7.75 / 204 ms / 17.0% |
| 运行 3 小时后 | 106 / 396 ms / 36.3% | 100 / 307 ms / 25.3% |

既然瓶颈在固件，就对比了不同仓库里同一颗芯片（`uwe5623_marlin3E_ott`）的 `wcnmodem.bin`：

| 来源 | 格式 | 大小（字节） | Platform Version |
|---|---|---|---|
| 原机 / hanjiang2022、30395597 仓库 | WCNM | 813056 | MARLIN3E_TRUNK_W21.10.3 |
| 盒子 `/lib/firmware/uwe5622/wcnmodem-38222.bin` | WCNM | 1753088 | MARLIN3E_20A_W21.03.3 |
| armbian/uwe5622、KryptonLee、NullYing 的 `.hex`（解码后） | WCNM | 1779712 | MARLIN3E_20A_W20.18.4 |
| khadas / senevo | WCNM | 815616 | MARLIN3E_20A_W21.36.3 |
| atdx/wifi-uwe5621-devmfc | WCNM | 830976 | MARLIN3E_20A_W22.47.2 |
| **CoreELEC/uwe5621ds `BSP/fw/wcnmodem.bin`** | **WCNE** | **831488** | **MARLIN3E_20A_W23.03.2**（2023-01-17，最新） |
| CoreELEC `BSP/fw/wcnmodem_usb.bin` | WCNE | 836096 | MARLIN3E_TRUNK_W21.44.5（USB 接口版，不适用） |

CoreELEC 的 `wcnmodem.bin` 是 **WCNE 组合镜像**（4 张子镜像），MD5 `f8f3ae27fc47d137f74844237c16c5e5`。ophub 内核驱动的 `wcn_boot.c` 本来就有 WCNE 解析分支（`IMG_HEAD_MAGIC_COMBINE`），所以**驱动不用改**，替换文件重启即可：

```bash
sudo cp -a /lib/firmware/uwe5621ds/wcnmodem.bin /lib/firmware/uwe5621ds/wcnmodem.bin.bak-orig
curl -fL -o /tmp/wcnmodem-W23.03.2.bin \
  https://raw.githubusercontent.com/CoreELEC/uwe5621ds/uwe5621ds/BSP/fw/wcnmodem.bin
md5sum /tmp/wcnmodem-W23.03.2.bin   # 应为 f8f3ae27fc47d137f74844237c16c5e5
sudo cp /tmp/wcnmodem-W23.03.2.bin /lib/firmware/uwe5621ds/wcnmodem.bin
sudo reboot
```

（仓库里的 `scripts/install-firmware.sh` 封装了下载/校验/备份/安装。）

开机 dmesg 确认：

```text
WCN: marlin_firmware_parse_image imagepack is WCNE type,need parse it
WCN: combin_img 4 marlin_firmware_write finish and successful
WCN: WCND at cmd read:WCN_VER:Platform Version:MARLIN3E_20A_W23.03.2~Project Version:uwe5623_marlin3E_ott~01-17-2023 13:32:44~
WCN: then marlin download finished and run ok
```

实测（3 分钟双向 ping，900 包 × 0.2s，刚开机）：

| 指标 | 旧固件 W21.10.3 | **新固件 W23.03.2** |
|---|---|---|
| 主机→盒子 p50 / p95 / max | 3.34 / 105 / 108 ms | **3.43 / 9.73 / 28.0 ms** |
| 主机→盒子 ≥100ms | 8.7% | **0** |
| 盒子→主机 p50 / p95 / max | 4.05 / 204 / 616 ms | **4.62 / 10.4 / 39.4 ms** |
| 盒子→主机 ≥100ms | 17.0% | **0** |
| 丢包（两个方向） | 1 + 2 | **0 + 0** |

后续验证：5G（临时锁 band=a）30 秒 150 包 max 6.3ms；恢复双频自动后重启自动选 5G ch44，150 包 max 7.4ms；2.4G 下动态 ARP/SSH 正常（5.6 的驱动补丁继续有效）。重启两次均稳定加载。

长期退化观察（断电重启后 30min / 1h / 2h / 3h 各一次 3 分钟双向 ping，900 包 × 0.2s，全程 2.4G ch1）：

| 检查点 | uptime | 主机→盒子 p50 / p95 / max / ≥100ms | 盒子→主机 p50 / p95 / max / ≥100ms |
|---|---|---|---|
| 30 min | ~8 min | 3.72 / 11.0 / 63.7 ms / 0 | 5.03 / 11.9 / 28.5 ms / 0 |
| 1 h | ~37 min | 3.57 / 8.27 / 109 ms / 1 | 4.47 / 9.45 / 29.0 ms / 0 |
| 2 h | ~1 h 37 min | 3.46 / 8.56 / 62.5 ms / 0 | 4.54 / 10.0 / 60.3 ms / 0 |
| 3 h | ~2 h 40 min | 3.32 / 8.05 / 54.9 ms / 0 | 4.25 / 9.55 / 41.9 ms / 0 |

新固件连续 3 小时无退化（4500 个包仅 1 个 ≥100ms）；对比旧固件 3 小时后 ≥100ms 25–36%、p95 300–400ms。13:31 断电重启验证：eth0 约 6 秒恢复、服务 active、WCNE 加载成功、WiFi 自动连 2.4G、动态 ARP/SSH 正常、30 秒 ping max 16 ms。

回退：`sudo cp /lib/firmware/uwe5621ds/wcnmodem.bin.bak-orig /lib/firmware/uwe5621ds/wcnmodem.bin && sudo reboot`。

> 详细版本对比与安装脚本见 [firmware/README.md](../firmware/README.md)。目前找到的版本里 W23.03.2 是最新的；未在公开仓库找到更新的同芯片固件。

---

## 六、注意事项

1. **不要热卸载驱动**：`modprobe -r` / `rmmod` 在模块状态不对时会卡死在 D 状态（`kthread_stop` 无法退出），甚至拖住关机流程。任何改动走「改文件 → 重启 → 看 dmesg」。
2. 加载失败会留下 `/var/lib/uwe5621ds/attempting` 标记，下次开机自动跳过加载以防 boot-loop；手动恢复：

```sh
sudo rm -f /var/lib/uwe5621ds/attempting
sudo systemctl start uwe5621ds
```

3. 双频同名 SSID 下偶尔会连到 2.4GHz，可固定 5GHz：

```sh
sudo nmcli connection modify zZ wifi.band a && sudo nmcli connection up zZ
```

4. 回退 DT 修改：把备份的 DTB 和 uEnv.txt 拷回并重启即可。

5. 固件升级后回退：`sudo cp /lib/firmware/uwe5621ds/wcnmodem.bin.bak-* /lib/firmware/uwe5621ds/wcnmodem.bin && sudo reboot`（原固件 W21.10.3 的 MD5 为 `35f143a6b75e14a8fbc03cbe24669dcc`；新固件 W23.03.2 为 `f8f3ae27fc47d137f74844237c16c5e5`）。

---

## 七、参考资料

- [ophub/amlogic-s9xxx-armbian #3727 meson S905L3 系列 UWE5621 驱动适配](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3727)
- [ophub/amlogic-s9xxx-armbian #3799 S905L3+UWE5621DS 未自动加载](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3799)
- [ophub/amlogic-s9xxx-armbian PR #3816 s905l3-cm211 开机自动加载](https://github.com/ophub/amlogic-s9xxx-armbian/pull/3816)
- [ophub/amlogic-s9xxx-armbian #3332 M302A SDIO ID 0x0000](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3332)
- [unifreq/linux-6.18.y m302a DTS](https://github.com/unifreq/linux-6.18.y/blob/main/arch/arm64/boot/dts/amlogic/meson-gxl-s905l3b-m302a-v2.dts)
- [NullYing/UWE5621DS-WIFI-Driver-For-Armbian](https://github.com/NullYing/UWE5621DS-WIFI-Driver-For-Armbian)
- [Jielun01a/s905l2-ttl-armbian M302A WiFi 蓝牙开机修复踩坑记录](https://github.com/Jielun01a/s905l2-ttl-armbian/blob/main/docs/M302A-WiFi蓝牙开机修复踩坑记录.md)
- [30395597/uwe5621ds-wifi-bt ROOT-CAUSE](https://github.com/30395597/uwe5621ds-wifi-bt/blob/main/docs/ROOT-CAUSE.md)
- [beity.fun 咪咕盒子 MGV2000-KLV5_GD 无线驱动篇](http://blog.beity.fun/index.php/archives/1174/)
- [CoreELEC/uwe5621ds](https://github.com/CoreELEC/uwe5621ds)：`BSP/fw/wcnmodem.bin`（MARLIN3E_20A_W23.03.2）来源
