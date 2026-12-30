#!/bin/sh
# M302A (S905L3B) UWE5621DS WiFi fix installer.
# Target: Armbian (Debian) on Magonghe M302A with kernel 6.18.x-ophub.
set -eu
if [ "$(id -u)" -ne 0 ]; then
    echo "run as root: sudo sh scripts/install.sh" >&2
    exit 1
fi
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/.." && pwd)
STAMP=$(date +%Y%m%d-%H%M%S)

echo "[1/4] install load script + systemd unit"
install -m 755 "$ROOT/scripts/uwe5621ds-load.sh" /usr/local/sbin/uwe5621ds-load.sh
install -m 644 "$ROOT/scripts/uwe5621ds.service" /etc/systemd/system/uwe5621ds.service

echo "[2/4] install modprobe options"
install -m 644 "$ROOT/modprobe.d/uwe5621ds.conf" /etc/modprobe.d/uwe5621ds.conf

echo "[3/4] install DTB and switch uEnv.txt"
DTB_OLD=/boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb
DTB_NEW=/boot/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb
if [ -f "$DTB_OLD" ] && [ -f /boot/uEnv.txt ]; then
    cp -a "$DTB_OLD" "$DTB_OLD.orig-$STAMP"
    cp -a "$ROOT/dtb/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb" "$DTB_NEW"
    if grep -q '^FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb$' /boot/uEnv.txt; then
        cp -a /boot/uEnv.txt "/boot/uEnv.txt.bak-$STAMP"
        sed -i 's#^FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2.dtb$#FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb#' /boot/uEnv.txt
        echo "    uEnv.txt FDT switched to meson-gxl-s905l3b-m302a-v2-uwe5621.dtb"
    elif grep -q '^FDT=/dtb/amlogic/meson-gxl-s905l3b-m302a-v2-uwe5621.dtb$' /boot/uEnv.txt; then
        echo "    uEnv.txt already points to the new DTB"
    else
        echo "    WARNING: unexpected FDT line in /boot/uEnv.txt; not modified:" >&2
        grep '^FDT=' /boot/uEnv.txt >&2 || true
    fi
else
    echo "    WARNING: DTB or uEnv.txt not found; skipped (not an Armbian amlogic boot layout?)" >&2
fi

echo "[4/4] enable service"
systemctl daemon-reload
systemctl enable uwe5621ds.service

echo
echo "Done. Reboot to apply:  sudo reboot"
echo "wlan0 appears ~20-45s after boot (the service waits 10s first)."
echo "Note: the rebuilt sprdwl_ng.ko is NOT installed (kernel-specific); see driver/README.md."
echo "Note: this setup was validated on Armbian 27.02.0 + kernel 6.18.71-ophub; other kernel/DTB versions need care."
