# 固件升级：`wcnmodem.bin`（W23.03.2）

> 作用：消除 UWE5621DS 在旧固件（`MARLIN3E_TRUNK_W21.10.3`）下约 10–30% 的 ~100ms ping 尖峰，以及连续运行数小时后抖动变大的退化现象。
> 驱动**无需改动**：ophub 内核自带的 `unisocwcn` 驱动 `wcn_boot.c` 已支持 WCNE 组合镜像格式（`IMG_HEAD_MAGIC_COMBINE`），直接放置即可加载。

## 版本对比

同一颗 UWE5621DS（Marlin3E，`uwe5623_marlin3E_ott`）的固件，各仓库里能翻到的版本：

| 来源 | 格式 | 大小（字节） | Platform Version | 编译时间 / 说明 |
|---|---|---|---|---|
| 盒子原固件 / hanjiang2022、30395597 仓库 | `WCNM` | 813056 | MARLIN3E_TRUNK_W21.10.3 | 2021；约 10–30% ≥100ms 尖峰，且随 uptime 退化 |
| 盒子 `/lib/firmware/uwe5622/wcnmodem-38222.bin` | `WCNM` | 1753088 | MARLIN3E_20A_W21.03.3 | 更旧 |
| armbian/uwe5622、KryptonLee、NullYing 的 `.hex` | `WCNM`（解码后） | 1779712 | MARLIN3E_20A_W20.18.4 | 更旧 |
| khadas / senevo 仓库 | `WCNM` | 815616 | MARLIN3E_20A_W21.36.3 | 更旧 |
| atdx/wifi-uwe5621-devmfc | `WCNM` | 830976 | MARLIN3E_20A_W22.47.2 | 更旧 |
| **CoreELEC/uwe5621ds `BSP/fw/wcnmodem.bin`** | **`WCNE`** | **831488** | **MARLIN3E_20A_W23.03.2** | **2023-01-17；目前找到的最新版** |
| CoreELEC `BSP/fw/wcnmodem_usb.bin` | `WCNE` | 836096 | MARLIN3E_TRUNK_W21.44.5 | USB 接口版，不适用 SDIO |

（顺带一提：`/lib/firmware/uwe5622/wcnmodem.bin` 与 `/lib/firmware/wcnmodem.bin` 是 Marlin3 lite / 其它芯片的固件，不是这块芯片用的，不要混用。）

当前使用的新固件：

- 大小：831488 字节
- MD5：`f8f3ae27fc47d137f74844237c16c5e5`
- 格式：`WCNE` 组合包，4 张子镜像（addr 0x40f00000 / 0x40500000 / 0x406a0000 / 0x40580000）
- 来源：<https://github.com/CoreELEC/uwe5621ds> → `BSP/fw/wcnmodem.bin`（分支 `uwe5621ds`）
- 直链：<https://raw.githubusercontent.com/CoreELEC/uwe5621ds/uwe5621ds/BSP/fw/wcnmodem.bin>
- 该文件在 CoreELEC/uwe5631-aml、oe-alliance-mirrors/sdio-uwe5621 仓库里也是同一份（MD5 相同）

> 未在本仓库内分发该二进制（版权归 Unisoc/Spreadtrum 等原权利人）；脚本会从上游直链下载并做 MD5 校验。

## 安装

```bash
# 在盒子上（root），任选其一：
sudo sh scripts/install-firmware.sh                # 自动下载 + 校验 + 备份 + 安装
sudo sh scripts/install-firmware.sh /path/to/wcnmodem.bin   # 或使用本地已下载的文件
sudo reboot
```

手动步骤（等价）：

```bash
sudo cp -a /lib/firmware/uwe5621ds/wcnmodem.bin /lib/firmware/uwe5621ds/wcnmodem.bin.bak-$(date +%Y%m%d)
curl -fL -o /tmp/wcnmodem-W23.03.2.bin \
  https://raw.githubusercontent.com/CoreELEC/uwe5621ds/uwe5621ds/BSP/fw/wcnmodem.bin
md5sum /tmp/wcnmodem-W23.03.2.bin      # 应为 f8f3ae27fc47d137f74844237c16c5e5
sudo cp /tmp/wcnmodem-W23.03.2.bin /lib/firmware/uwe5621ds/wcnmodem.bin
sudo sync && sudo reboot
```

## 验证

开机后查看 dmesg，应看到：

```text
WCN: marlin_firmware_parse_image imagepack is WCNE type,need parse it
WCN: marlin marlin_firmware_write imagepack is WCNE type,need parse it
WCN: combin_img 4 marlin_firmware_write finish and successful
WCN: WCND at cmd read:WCN_VER:Platform Version:MARLIN3E_20A_W23.03.2~Project Version:uwe5623_marlin3E_ott~01-17-2023 13:32:44~
WCN: then marlin download finished and run ok
```

```bash
strings -a /lib/firmware/uwe5621ds/wcnmodem.bin | grep "Platform Version"
# Platform Version:MARLIN3E_20A_W23.03.2
```

## 实测效果（本机，2026-12-31）

3 分钟双向 ping（900 包 × 0.2s，盒子刚开机）：

| 指标 | 旧固件 W21.10.3（刚开机） | **新固件 W23.03.2（刚开机）** |
|---|---|---|
| 主机→盒子 p50 / p95 / max | 3.34 / 105 / 108 ms | **3.43 / 9.73 / 28.0 ms** |
| 主机→盒子 ≥100ms | 8.7% | **0** |
| 盒子→主机 p50 / p95 / max | 4.05 / 204 / 616 ms | **4.62 / 10.4 / 39.4 ms** |
| 盒子→主机 ≥100ms | 17.0% | **0** |
| 丢包 | 1 + 2 | **0 + 0** |

- 旧固件运行 3 小时后退化到：主机→盒子 p95 396ms、≥100ms 36.3%；盒子→主机 p95 307ms、≥100ms 25.3%。
- 新固件：5G 下 30 秒 150 包 max 6.3ms；重启两次（2.4G / 5G 各一次）均正常加载、动态 ARP 解析与 SSH 正常。

长期退化观察（同一盒子，30min / 1h / 2h / 3h 各测一次 3 分钟双向 ping，900 包 × 0.2s）：

| 检查点 | 距断电重启的 uptime | 主机→盒子 p50 / p95 / max / ≥100ms | 盒子→主机 p50 / p95 / max / ≥100ms |
|---|---|---|---|
| 30 min | ~8 min | 3.72 / 11.0 / 63.7 ms / 0 | 5.03 / 11.9 / 28.5 ms / 0 |
| 1 h | ~37 min | 3.57 / 8.27 / 109 ms / 1 | 4.47 / 9.45 / 29.0 ms / 0 |
| 2 h | ~1 h 37 min | 3.46 / 8.56 / 62.5 ms / 0 | 4.54 / 10.0 / 60.3 ms / 0 |
| 3 h | ~2 h 40 min | 3.32 / 8.05 / 54.9 ms / 0 | 4.25 / 9.55 / 41.9 ms / 0 |

- 全程双频自动、落在 2.4G ch1（此前 5G 下旧固件 3 小时退化到 ≥100ms 25–36%、p95 300–400ms）；新固件 4500 个包中仅 1 个 ≥100ms。
- 断电重启（13:31）验证：eth0 约 6 秒恢复、服务 active、WCNE 加载成功、WiFi 自动连 2.4G、动态 ARP/SSH 正常、30 秒 ping max 16 ms。
- 原始日志见 [docs/tuning-notes.md](../docs/tuning-notes.md) 末尾“固件升级”一节。

## 回退

```bash
ls -l /lib/firmware/uwe5621ds/wcnmodem.bin.bak-*   # 安装脚本会保留原固件
sudo cp /lib/firmware/uwe5621ds/wcnmodem.bin.bak-<日期> /lib/firmware/uwe5621ds/wcnmodem.bin
sudo reboot
```

（盒子原机备份还可从 `/lib/firmware/uwe5622/wcnmodem-38222.bin`（W21.03.3）或各仓库重新获取 W21.10.3。）
