#!/bin/sh
# Load the UWE5621DS WiFi driver with a boot-loop guard.
# v3: power-cycle the module while the 32k clock stays on, let it boot,
# then re-enumerate the SDIO host before loading the driver.
set -u

STATE_DIR=/var/lib/uwe5621ds
MARKER="$STATE_DIR/attempting"
TAG=uwe5621ds
# On this M302A box the WiFi module power/reset enable is GPIOX_6
# (gpiochip1 line 85); low = off, released/high = on.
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
