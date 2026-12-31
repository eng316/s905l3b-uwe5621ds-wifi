# 中兴 B860AV3.2-M / B860AV3.1-M2（S905L3B）UWE5621DS WiFi 热重启失效修复与调优

> 实测机顶盒：**中兴 B860AV3.2-M / B860AV3.1-M2**（Amlogic S905L3B / GXLX2，WiFi 芯片 UNISOC UWE5621DS）
> 系统：Armbian 27.02.0（Debian 12 bookworm），内核 `6.18.71-ophub`；镜像与 DTB 使用 `s905l3b-m302a`（`meson-gxl-s905l3b-m302a-v2.dtb`）

## 这是什么

> 说明：实测机为中兴 B860AV3.2-M / B860AV3.1-M2（S905L3），但用的是 `s905l3b-m302a` 的 Armbian 镜像，
> 因此 DTB 文件名与部分路径仍带 m302a 字样。

> 仓库地址：https://github.com/eng316/s905l3b-uwe5621ds-wifi

一台刷了 Armbian（`s905l3b-m302a` 镜像）的中兴 B860AV3.2-M / B860AV3.1-M2 机顶盒，WiFi 芯片是 UWE5621DS。**断电冷启动 WiFi 正常，普通 `reboot` 热重启后 WiFi 驱动加载失败**，必须拔电才能恢复。本仓库记录了完整的排查过程、根因，以及可直接复用的修复文件：

1. **热重启修复**：DTB 修正 + 开机加载脚本（已成对验证冷启动/热重启均可自动恢复）；
2. **抖动/吞吐调优**：`rx_busy_poll_n=800` + 重编 `sprdwl_ng.ko`（附补丁），以及一份“为什么 104ms 尖峰消不掉”的完整实验记录；
3. **固件升级（彻底解决抖动）**：换成 CoreELEC 仓库的 `MARLIN3E_20A_W23.03.2` 固件后，~100ms 尖峰和随运行时间退化都消失（3 分钟双向 ping 0 丢包、p95 < 11ms、max < 40ms），驱动无需改动。

## 根因（一句话版）

- 本机 UWE5621DS 的电源/复位使能脚是 **GPIOX_6（GPIO 85）**，但 mainline `meson-gxl-s905l3b-m302a-v2.dtb` 的 `sdio-pwrseq` 复位脚写的是 **GPIOX_12（91）**（DTB 注释写明是给 Realtek RTL8189FTV 用的）→ 热重启时芯片从未真正断电复位，驱动加载报 `sdio pt read fail ret:-19`（`card_dump_flag` 闩锁）或卡在 `check_cp_ready sync=0xf0f0f0f2`。
- 修复：把 DTB 的复位脚改回 GPIOX_6 并加上电/断电延时；再加一个开机脚本做 `GPIO85 断电 → SDIO 重枚举 → modprobe` 双保险。
- 后续还发现并修复了 **2.4G 下 ARP/广播丢失**：Marlin3E 固件每次关联后会丢掉广播帧直到主机重发 `WIFI_CMD_NOTIFY_IP_ACQUIRED`，2.4G 存在时序竞态（5G 正常）。驱动补丁 0003 在关联/获取 IP 后延迟 500ms 重发通知。详见文章 5.6 节。
- 旧固件（`MARLIN3E_TRUNK_W21.10.3`）的省电/DTIM 行为导致约 10–30% 的 ~100ms ping 尖峰，且连续运行数小时后会退化；**更换为 `MARLIN3E_20A_W23.03.2` 固件后这些问题消失**（驱动 `wcn_boot.c` 原生支持 WCNE 组合镜像，无需重编）。详见 [firmware/README.md](firmware/README.md) 与文章 5.7 节。

完整分析见 [docs/fix-article.md](docs/fix-article.md)。

## 目录结构

```
.
├── README.md
├── LICENSE                       # GPL-2.0（驱动相关部分沿用上游许可）
├── docs/
│   ├── fix-article.md            # 完整排查/根因/修复/调优文章（CSDN 版）
│   └── tuning-notes.md           # 调优实验原始记录（含所有失败路径）
├── firmware/
│   └── README.md                 # 固件升级：W23.03.2 版本对比、安装、验证、回退
├── dtb/
│   ├── 0001-m302a-v2-uwe5621-sdio-pwrseq.patch   # 相对原 DTS 的最小 diff
│   ├── meson-gxl-s905l3b-m302a-v2-uwe5621.dts    # 修改后的反编译 DTS
│   ├── meson-gxl-s905l3b-m302a-v2-uwe5621.dtb    # 修改后的 DTB（可直接用）
│   └── README.md
├── scripts/
│   ├── install.sh                # 一键安装脚本（root）
│   ├── install-firmware.sh       # 下载/校验/备份/安装 W23.03.2 固件（root）
│   ├── uwe5621ds-load.sh         # 开机加载脚本（含 boot-loop 防呆）
│   └── uwe5621ds.service         # systemd oneshot 服务
├── modprobe.d/
│   └── uwe5621ds.conf            # 模块参数
└── driver/
    ├── README.md                 # 重编 sprdwl_ng.ko 的坑与步骤
    ├── patches/
    │   ├── 0001-sprdwl_ng-ndo_siocdevprivate-backport.patch
    │   └── 0002-sprdwl_ng-force_awake-param.patch
    └── sprdwl_ng.mod.c           # 无 modpost 时手工使用的模块元数据
```

## 安装

在盒子（Armbian，root）上：

```bash
git clone https://github.com/eng316/s905l3b-uwe5621ds-wifi.git
cd s905l3b-uwe5621ds-wifi
sudo sh scripts/install.sh
sudo reboot
```

`install.sh` 会：安装加载脚本与服务（并 `enable`）、写入 `/etc/modprobe.d/uwe5621ds.conf`、备份并替换 DTB、把 `/boot/uEnv.txt` 的 `FDT=` 指向新 DTB。**重启后约 20–45 秒** `wlan0` 出现并自动连接已保存的 WiFi（由 NetworkManager 管理）。

> 说明：`install.sh` 只安装脚本/DTB/参数，**不**安装重编的 `sprdwl_ng.ko`（内核版本相关，需要按 [driver/README.md](driver/README.md) 自行编译）。不重编也能正常修复热重启；重编只是进一步减小轮询抖动。
>
> 想彻底消除 ping 的 ~100ms 尖峰并避免运行数小时后抖动变大，再执行**固件升级**（可选，驱动无需重编）：
>
> ```bash
> sudo sh scripts/install-firmware.sh
> sudo reboot
> ```
>
> 脚本会从 CoreELEC/uwe5621ds 下载 `wcnmodem.bin`（MD5 `f8f3ae27fc47d137f74844237c16c5e5`）、校验、备份原固件后安装。详见 [firmware/README.md](firmware/README.md)。

### 手动安装（不想跑脚本时）

```bash
sudo install -m755 scripts/uwe5621ds-load.sh /usr/local/sbin/uwe5621ds-load.sh
sudo install -m644 scripts/uwe5621ds.service /etc/systemd/system/uwe5621ds.service
sudo install -m644 modprobe.d/uwe5621ds.conf /etc/modprobe.d/uwe5621ds.conf
sudo cp -a /boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb /boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb.orig
sudo cp dtb/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb /boot/dtb/amlogic/
sudo cp -a /boot/uEnv.txt /boot/uEnv.txt.bak
sudo sed -i 's#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb$#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb#' /boot/uEnv.txt
sudo systemctl daemon-reload && sudo systemctl enable uwe5621ds.service
sudo reboot
```

## 验证结果

| 场景 | 结果 |
|---|---|
| 断电冷启动 | ✅ 自动恢复 |
| 普通 `reboot` 热重启 ×N | ✅ 自动恢复 |
| `sysrq-b` 热重启 | ✅ 自动恢复 |
| 新 DTB 连续多次开机 | ✅ 全部成功 |

调优后的 5G 表现（锁 BSSID，iperf3 60s + ping 100×0.2s）：

| 指标 | 调优前 | 调优后 |
|---|---|---|
| ping p50 | ~23 ms | **2.74 ms** |
| ping p75 | 104 ms | **4.5 ms** |
| ping p90/p95 | — | 104 ms（~10% 尖峰） |
| TCP 上行 | 42.9–45.8 Mbit/s | **44.2 Mbit/s** |
| TCP 下行 | 41.3–41.8 Mbit/s | **43.5 Mbit/s** |

> 上表是**旧固件 W21.10.3 + 主机侧调优**下的表现：约 10% 的 ~104ms 尖峰来自固件内部省电唤醒周期（与 AP DTIM 对齐），主机侧 8 条路径验证无法消除；而且连续运行 3 小时后会退化（≥100ms 占 25–36%，p95 300–400ms）。
>
> **升级固件到 W23.03.2 后这些问题消失**（3 分钟双向 ping，900 包 × 0.2s，刚开机）：
>
> | 指标 | 旧固件 W21.10.3 | **新固件 W23.03.2** |
> |---|---|---|
> | 主机→盒子 p50 / p95 / max | 3.34 / 105 / 108 ms | **3.43 / 9.73 / 28.0 ms** |
> | 主机→盒子 ≥100ms | 8.7% | **0** |
> | 盒子→主机 p50 / p95 / max | 4.05 / 204 / 616 ms | **4.62 / 10.4 / 39.4 ms** |
> | 盒子→主机 ≥100ms | 17.0% | **0** |
> | 丢包（两个方向） | 1 + 2 | **0 + 0** |
>
> 5G 下 30 秒 150 包 max 6.3 ms；2.4G 动态 ARP/SSH 正常；重启两次均稳定加载。断电重启后连续 3 小时监测（30min/1h/2h/3h 四个检查点各 900 包）**无退化**：p95 8–12ms，4500 个包中仅 1 个 ≥100ms（旧固件 3 小时后 ≥100ms 占 25–36%）。详见 [firmware/README.md](firmware/README.md) 与 [docs/fix-article.md](docs/fix-article.md) 5.7 节。

## 已知限制 / 注意

- **不要 `rmmod`/`modprobe -r` 驱动**：模块状态不对时会卡死在 D 状态，甚至拖住关机。改完直接重启。
- **偶发开机卡死在 mmc 重枚举环节**（低概率，与本仓库修复无关）：物理断电 10 秒可恢复。
- 频繁硬重启后 AP 可能“挂起”旧 MAC（关联成功但握手无数据帧）：临时 `nmcli con mod zZ 802-11-wireless.cloned-mac-address random && nmcli con up zZ`，测完改回 `permanent`。
- 日常**无需**锁定 5GHz；`band`/`bssid` 只在对比测试时锁。
- 换固件后若想回退，见下方“回退”与 [firmware/README.md](firmware/README.md)。

## 回退

- DTB：把备份的 `…-v2.dtb.orig*` 与 `uEnv.txt.bak*` 拷回并重启。
- 驱动：用 `driver/README.md` 里提到的 `sprdwl_ng.ko.orig-*` 覆盖回去（如保留过）。
- 脚本/服务：`systemctl disable --now uwe5621ds.service`，并删掉 `/etc/modprobe.d/uwe5621ds.conf`。
- 固件：`sudo cp /lib/firmware/uwe5621ds/wcnmodem.bin.bak-<时间> /lib/firmware/uwe5621ds/wcnmodem.bin && sudo reboot`（`install-firmware.sh` 会自动备份原固件）。

## 参考出处

- ophub/amlogic-s9xxx-armbian [#3727](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3727)、[#3799](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3799)、[#3332](https://github.com/ophub/amlogic-s9xxx-armbian/issues/3332)、[PR #3816](https://github.com/ophub/amlogic-s9xxx-armbian/pull/3816)
- 驱动源码基础：[greeneert/uwe5621ds-armbian-driver](https://github.com/greeneert/uwe5621ds-armbian-driver)（DKMS 版，本仓库补丁基于它）
- [unifreq/linux-6.18.y](https://github.com/unifreq/linux-6.18.y)（m302a DTS）
- [NullYing/UWE5621DS-WIFI-Driver-For-Armbian](https://github.com/NullYing/UWE5621DS-WIFI-Driver-For-Armbian)
- [Jielun01a/s905l2-ttl-armbian M302A 踩坑记录](https://github.com/Jielun01a/s905l2-ttl-armbian/blob/main/docs/M302A-WiFi蓝牙开机修复踩坑记录.md)
- [CoreELEC/uwe5621ds](https://github.com/CoreELEC/uwe5621ds)：W23.03.2 固件来源（`BSP/fw/wcnmodem.bin`）

## 许可

- `driver/patches/`、`driver/sprdwl_ng.mod.c`、`LICENSE`：GPL-2.0（源自 Unisoc/Spreadtrum 驱动，遵循上游许可）。
- 脚本、文档：同样以 GPL-2.0 发布，可自由使用、修改、转载（注明出处即可）。
