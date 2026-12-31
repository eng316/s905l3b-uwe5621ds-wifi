# 驱动补丁与重编说明

基础源码：[greeneert/uwe5621ds-armbian-driver](https://github.com/greeneert/uwe5621ds-armbian-driver)（DKMS 版，UWE5621DS，支持 Amlogic S905L3(B)）。
本仓库只提供两个针对 `sprdwl_ng`（`unisocwifi/`）的补丁，**不**包含完整驱动源码。

## 补丁

| 文件 | 作用 | 是否影响默认行为 |
|---|---|---|
| `patches/0001-sprdwl_ng-ndo_siocdevprivate-backport.patch` | Linux ≥6.18 不再把 `SIOCDEVPRIVATE` 转发给 `ndo_do_ioctl`，补上 `ndo_siocdevprivate` 转发，使 `SETSUSPENDMODE` 等私有 ioctl 可用 | 否（只是把旧通道接回） |
| `patches/0002-sprdwl_ng-force_awake-param.patch` | 新增 `force_awake` 模块参数（拒绝固件睡眠请求） | 默认 0，不启用 |
| `patches/0003-sprdwl_ng-ipv4-renotify-delay.patch` | 关联/获取 IP 后延迟 500ms 重发 `WIFI_CMD_NOTIFY_IP_ACQUIRED`，修复 2.4G 下固件丢弃广播/ARP 的时序竞态 | 是（修复 2.4G 收不到 ARP） |

应用方式（在驱动源码根目录）：

```sh
patch -p1 < 0001-sprdwl_ng-ndo_siocdevprivate-backport.patch
patch -p1 < 0002-sprdwl_ng-force_awake-param.patch
patch -p1 < 0003-sprdwl_ng-ipv4-renotify-delay.patch
```

> **重要**：`force_awake=1` 经实测**有害**——开机约 1 小时后固件进入深睡，ping 全面恶化到 100–170ms。参数保留是为记录实验，**不要在生产配置里启用**（`modprobe.d` 里也不要写）。后续真正有用的是 `uwe5621_bsp_sdio` 的 `rx_busy_poll_n=800`（模块自带参数，无需重编）。

## 在盒子上重编 `sprdwl_ng.ko`（6.18.71-ophub 实测记录）

盒子没有 `/lib/modules/$(uname -r)/build`，需要自己准备内核构建头/脚本。我们实测踩过的坑：

1. **准备内核构建树**：用盒子的 `/boot/config-6.18.71-ophub` 作为 `.config`，`make olddefconfig && make modules_prepare`。`modules_prepare` 会生成 `scripts/mod/modpost` 与 `Module.symvers`（即“modpost 是关键”的产物）。
2. **headers 的 gcc15 标志**：DKMS 头里的 Makefile 带有 `-fmin-function-alignment` 等 gcc15 才认识的标志，旧 gcc 会报错——在 headers 的 Makefile 里注释掉该行（原文件备份为 `Makefile.orig-tuning`）。
3. **modpost 二进制 glibc 不兼容**：`make modules_prepare` 编出来的 `modpost` 在盒子上跑不起来（备份为 `modpost.broken-glibc`）。
4. **绕过 modpost 的方法**：配置 `CONFIG_MODVERSIONS=n`，**手写** `sprdwl_ng.mod.c`（本目录提供的 `sprdwl_ng.mod.c`，包含 `vermagic`、`.gnu.linkonce.this_module` 段与 depends/license 等信息），用 `ld -r` 把 `sprdwl_ng.o` 与 `.mod.o` 链接成 `.ko`。
5. 只编 `unisocwifi`（`sprdwl_ng.ko`），不要动 `uwe5621_bsp_sdio`（除非必要）。产物替换前先备份原模块：`sprdwl_ng.ko.orig-tuning`、`sprdwl_ng.ko.orig-tuning2`。

构建/安装后记得 `depmod -a`，重启验证（**不要** `rmmod` 热卸载）。

## 运行时参数（最终保留）

`/etc/modprobe.d/uwe5621ds.conf`：

```text
options uwe5621_bsp_sdio sdio_host=d0070000.mmc rx_busy_poll_n=800
```

- `sdio_host=d0070000.mmc`：指定 SDIO 主机（本机 mmc0）。
- `rx_busy_poll_n=800`：RX 轮询模式下，有数据后做 800 次 `rx_busy_poll_us=500us` 快速空轮询（忙窗口 400ms），大幅降低延迟中位数。
- `rx_poll_us` 保持默认 20000（降小会空轮询占总线）。

## 解释：为什么 inband IRQ 不可用

给 `mmc@70000` 加 `cap-sdio-irq` + `irq_type=1` 后 `sdio_claim_irq` 能成功，但固件从不拉 DAT1（inband 状态下 CP FIFO 有数据、DAT1 恒高），与 ophub 源码注释 “CP inband int never arrives” 一致；只能 polling。详见 `../docs/fix-article.md` 第五节。
