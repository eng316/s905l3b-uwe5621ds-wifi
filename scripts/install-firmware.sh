#!/bin/sh
# Install the newer UWE5621DS wcnmodem.bin (MARLIN3E_20A_W23.03.2, WCNE image)
# taken from CoreELEC/uwe5621ds. Fixes the ~100ms ping spikes and the
# jitter growth with uptime seen on the stock W21.10.3 firmware.
#
# Usage:
#   sudo sh scripts/install-firmware.sh                 # download from upstream
#   sudo sh scripts/install-firmware.sh /path/to/file   # use a local file
set -eu

FW_URL="https://raw.githubusercontent.com/CoreELEC/uwe5621ds/uwe5621ds/BSP/fw/wcnmodem.bin"
FW_MD5="f8f3ae27fc47d137f74844237c16c5e5"
FW_DIR="/lib/firmware/uwe5621ds"
FW_DEST="$FW_DIR/wcnmodem.bin"
TMP="/tmp/wcnmodem-W23.03.2.bin"

if [ "$(id -u)" -ne 0 ]; then
	echo "Please run as root (sudo sh $0 ...)" >&2
	exit 1
fi

if [ "${1:-}" != "" ]; then
	SRC="$1"
	if [ ! -f "$SRC" ]; then
		echo "ERROR: file not found: $SRC" >&2
		exit 1
	fi
	echo "Using local file: $SRC"
else
	echo "Downloading $FW_URL ..."
	if command -v curl >/dev/null 2>&1; then
		curl -fL --retry 3 -o "$TMP" "$FW_URL"
	elif command -v wget >/dev/null 2>&1; then
		wget -O "$TMP" "$FW_URL"
	else
		echo "ERROR: neither curl nor wget available; pass a local file path." >&2
		exit 1
	fi
	SRC="$TMP"
fi

GOT_MD5=$(md5sum "$SRC" | awk '{print $1}')
if [ "$GOT_MD5" != "$FW_MD5" ]; then
	echo "ERROR: md5 mismatch: got $GOT_MD5, expected $FW_MD5" >&2
	echo "Refusing to install. Expected file: $FW_URL" >&2
	exit 1
fi
echo "MD5 OK: $GOT_MD5"

if [ ! -d "$FW_DIR" ]; then
	echo "ERROR: $FW_DIR does not exist (is this an Armbian UWE5621DS system?)" >&2
	exit 1
fi

if [ -f "$FW_DEST" ]; then
	BAK="$FW_DEST.bak-$(date +%Y%m%d-%H%M%S)"
	cp -a "$FW_DEST" "$BAK"
	echo "Backup: $BAK"
fi

# Do not replace the original backup on re-runs; keep a fixed copy of the stock firmware once.
if [ -f "$FW_DEST" ] && [ "$(md5sum "$FW_DEST" | awk '{print $1}')" != "$FW_MD5" ] && [ ! -f "$FW_DEST.bak-orig" ]; then
	cp -a "$FW_DEST" "$FW_DEST.bak-orig"
	echo "Original firmware kept at: $FW_DEST.bak-orig"
fi

cp "$SRC" "$FW_DEST"
sync
echo "Installed: $FW_DEST"
echo "Platform version now: $(strings -a "$FW_DEST" | grep -m1 'Platform Version' || echo unknown)"
echo
echo "Reboot to load the new firmware:  sudo reboot"
echo "After reboot check:  dmesg | grep -E 'WCNE|Platform Version|download finished'"
echo "Rollback: sudo cp $FW_DEST.bak-<timestamp> $FW_DEST && sudo reboot"
