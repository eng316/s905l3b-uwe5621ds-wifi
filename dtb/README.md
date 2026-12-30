# DTB 修正：m302a-v2 → UWE5621DS 复位脚

## 改了什么

原 `meson-gxl-s905l3b-m302a-v2.dtb` 的 `sdio-pwrseq`：

```dts
reset-gpios = <&gpio GPIOX_12 GPIO_ACTIVE_LOW>;   /* 91，给 RTL8189FTV 用的 */
```

改为：

```dts
reset-gpios = <&gpio GPIOX_6 GPIO_ACTIVE_LOW>;    /* 85，本机 UWE5621DS 的电源/复位使能 */
post-power-on-delay-ms = <1000>;
power-off-delay-us = <10000>;
```

其余属性/节点保持不变（GPU OPP 限制、eMMC 25MHz、HDMI quirk 等都保留 v2 的修正）。
差异见 [0001-m302a-v2-uwe5621-sdio-pwrseq.patch](0001-m302a-v2-uwe5621-sdio-pwrseq.patch)。

## 文件说明

- `meson-gxl-s905l3b-m302a-v2-uwe5621.dtb` —— 可直接使用的编译产物（对应内核 6.18.71-ophub 的 m302a-v2 同源 DTB）。
- `meson-gxl-s905l3b-m302a-v2-uwe5621.dts` —— 用 `dtc -I dtb -O dts` 反编译得到的源码（含数值 phandle，仅作参考/再编辑用）。
- `0001-m302a-v2-uwe5621-sdio-pwrseq.patch` —— 相对原反编译 DTS 的最小 diff。

## 从原始 DTB 重新生成

```sh
# 1) 取盒子当前的 v2 dtb 并反编译
scp omo@<盒子IP>:/boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb .
dtc -I dtb -O dts -o m302a-v2.dts meson-gxl-s905l3b-m302a-v2.dtb

# 2) 编辑 m302a-v2.dts：
#    找到 sdio-pwrseq 节点，把 reset-gpios 的第二个值 0x5b 改成 0x55
#    （0x28 是 periphs GPIO 控制器 phandle；0x55=GPIOX_6=85；0x01=ACTIVE_LOW），
#    并加入 post-power-on-delay-ms = <0x3e8>; power-off-delay-us = <0x2710>;
#    也可以直接打补丁：
patch -p1 < 0001-m302a-v2-uwe5621-sdio-pwrseq.patch

# 3) 重新编译
dtc -I dts -O dtb -o meson-gxl-s905l3b-m302a-v2-uwe5621.dtb m302a-v2.dts
# 编译时的 unit_address_vs_reg / simple_bus_reg 等 warning 是原 DTB 就有的，可忽略。

# 4) 安装（先备份！）
sudo cp -a /boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb /boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb.orig-$(date +%Y%m%d)
sudo cp meson-gxl-s905l3b-m302a-v2-uwe5621.dtb /boot/dtb/amlogic/
sudo sed -i 's#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb$#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb#' /boot/uEnv.txt
sudo reboot
```

## 验证

```sh
gpioinfo gpiochip1 | grep -E 'line +(85|91):'
# 期望：line 85 ... "reset" output active-low [used]
#       line 91 ... unused input
```

启动日志中应看到 `meson-gx-mmc d0070000.mmc: allocated mmc-pwrseq`、`mmc0: new UHS-I speed SDR104 SDIO card at address 8800`、`aml_wifi_stub: bound wifi_en to sdio-pwrseq reset-gpios`、`WCN: then marlin download finished and run ok`。

## 注意

- 本 DTB 来自 `meson-gxl-s905l3b-m302a-v2.dtb`（v2 版含 GPU OPP 500MHz 上限、eMMC 25MHz 上限、HDMI 寄存器 quirk）。**不要**直接换用非 v2 的 `m302a.dtb`（它用 GPIOX_6 但缺上述稳定性修正，且带一个惰性 mt7668 wifi@1 节点）。
- 若你的盒子不是 M302A 或 DTB 版本不同，请按“从原始 DTB 重新生成”的流程自行改，不要盲目套用本 dtb。
