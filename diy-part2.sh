#!/bin/bash
#
# https://github.com/P3TERX/Actions-OpenWrt
# File name: diy-part2.sh
# Description: OpenWrt DIY script part 2 (After Update feeds)
#
# Copyright (c) 2019-2024 P3TERX <https://p3terx.com>
#
# This is free software, licensed under the MIT License.
# See /LICENSE for more information.
#
set -e

# Modify default IP
#sed -i 's/192.168.1.1/192.168.50.5/g' package/base-files/files/bin/config_generate

# Modify default theme
#sed -i 's/luci-theme-bootstrap/luci-theme-argon/g' feeds/luci/collections/luci/Makefile

# Modify hostname
#sed -i 's/OpenWrt/P3TERX-Router/g' package/base-files/files/bin/config_generate

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Pin sing-box to 1.13.21 (1.13.x config compatibility + Go 1.27 tailscale fix)
# while keeping passwall_packages tracking main for all other proxy cores.
SINGBOX_MAKEFILE="$SCRIPT_DIR/patches/sing-box/Makefile"
test -f "$SINGBOX_MAKEFILE"
cp "$SINGBOX_MAKEFILE" feeds/passwall_packages/sing-box/Makefile
grep -q '^PKG_VERSION:=1\.13\.21$' feeds/passwall_packages/sing-box/Makefile

# Drop the upstream feed's mosdns definition and use sbwml's maintained v5 copy.
# Keep feeds/passwall_packages/v2ray-geodata (full Loyalsoldier geoip+geosite)
# so mosdns, passwall, and honk share complete geodata instead of CN-only data.
rm -rf feeds/packages/net/mosdns package/feeds/packages/mosdns
rm -rf feeds/packages/net/v2ray-geodata package/feeds/packages/v2ray-geodata
if [ -d package/mosdns/.git ]; then
  git -C package/mosdns pull --ff-only
else
  rm -rf package/mosdns
  git clone https://github.com/sbwml/luci-app-mosdns -b v5 package/mosdns
fi

# fwknop (SPA port-knocking) and squeezelite (network audio player) are unused
# on this router, but their optional-feature Kconfig menus contain dependency
# cycles that make `make defconfig` fail globally. Remove them from the feed
# checkouts and the installed package links, then rebuild the feed index so the
# later `feeds install -a` (run by make defconfig) cannot bring them back.
rm -rf feeds/packages/net/fwknop
rm -rf feeds/packages/sound/squeezelite
rm -rf feeds/luci/applications/luci-app-fwknopd
rm -rf package/feeds/packages/fwknop
rm -rf package/feeds/packages/squeezelite
rm -rf package/feeds/luci/luci-app-fwknopd
./scripts/feeds update -i >/dev/null 2>&1
rm -rf tmp

test ! -e feeds/packages/net/fwknop
test ! -e feeds/packages/sound/squeezelite
test ! -e feeds/luci/applications/luci-app-fwknopd
test ! -e package/feeds/packages/fwknop
test ! -e package/feeds/packages/squeezelite
test ! -e package/feeds/luci/luci-app-fwknopd

# Harden autosamba/20-smb idempotently:
# - fix config_foreach section type (samba4 -> samba)
# - serialize add/remove hotplug events with flock and load UCI after wait_for_init
python3 - <<'PY'
from pathlib import Path
import sys

p = Path("package/emortal/autosamba/files/20-smb")
src = p.read_text(encoding="utf-8")
if "autosamba.lock" in src:
    sys.exit(0)

old_top = "config_load samba4\nconfig_foreach chk_en samba4\n\n"
old_add = "\twait_for_init\n\n\tcat /proc/mounts"
old_rem = "\tremove)\n\t\ti=0\n"

for needle, name in [(old_top, "old_top"), (old_add, "old_add"), (old_rem, "old_rem")]:
    if needle not in src:
        raise SystemExit(f"Expected block not found in 20-smb: {name}")

new_add = (
    "\twait_for_init\n\n"
    "\tcommand -v flock >/dev/null 2>&1 && { mkdir -p /var/lock; exec 9>/var/lock/autosamba.lock; flock 9; }\n"
    "\tconfig_load samba4\n"
    "\tconfig_foreach chk_en samba\n\n"
    "\tcat /proc/mounts"
)
new_rem = (
    "\tremove)\n"
    "\t\tcommand -v flock >/dev/null 2>&1 && { mkdir -p /var/lock; exec 9>/var/lock/autosamba.lock; flock 9; }\n"
    "\t\ti=0\n"
)

out = src.replace(old_top, "", 1).replace(old_add, new_add, 1).replace(old_rem, new_rem, 1)
p.write_text(out, encoding="utf-8")
PY
sh -n package/emortal/autosamba/files/20-smb

# Fix automount/15-automount inverted skip condition so /boot (LABEL=kernel),
# /rom (squashfs), /overlay (f2fs/ext4), already-mounted partitions, and
# unformatted/BIOS-boot partitions (sda128) are never mounted under /mnt/*.
python3 - <<'PY'
from pathlib import Path

p = Path("package/emortal/automount/files/15-automount")
fixed = """#!/bin/sh

# Copyright (C) 2015 OpenWrt.org

blkdev=`dirname $DEVPATH`
basename=`basename $blkdev`
device=`basename $DEVPATH`

if [ "$basename" != "block" ] && [ -z "${device##sd*}" ]; then
\tcase "$ACTION" in
\t\tadd)
\t\t\tgrep -q "^/dev/$device " /proc/mounts && exit 0
\t\t\tbinfo=`block info /dev/$device 2>/dev/null`
\t\t\t[ -z "$binfo" ] && exit 0
\t\t\techo "$binfo" | grep -qE '(LABEL="kernel"|TYPE="squashfs"|TYPE="f2fs"|TYPE="ext4"|MOUNT="/boot"|MOUNT="/rom"|MOUNT="/overlay")' && exit 0
\t\t\tmkdir -p /mnt/$device
\t\t\tchmod 777 /mnt/$device
\t\t\tmount -o rw,noatime,discard /dev/$device /mnt/$device 2>/dev/null || mount -o rw,noatime /dev/$device /mnt/$device
\t\t\t;;
\t\tremove)
\t\t\tmountpoint=`mount | grep "^/dev/$device " | sed 's/.* on \\(.*\\) type.*/\\1/'`
\t\t\t[ -n "$mountpoint" ] && umount -l "$mountpoint"
\t\t\t;;
\tesac
fi
"""
p.write_text(fixed, encoding="utf-8")
PY
chmod +x package/emortal/automount/files/15-automount
sh -n package/emortal/automount/files/15-automount

# Passwall luci-app: use official Openwrt-Passwall feed (passwall_luci, newer than
# immortalwrt bundled). Do NOT delete it — let it install normally so defconfig
# can expand INCLUDE_* options. INCLUDE_ShadowsocksR_Libev_Client is set to
# 'not set' in .config to avoid pulling shadowsocksr-libev (build failure).
# (Previously rm -rf feeds/passwall_luci/luci-app-passwall here — broke install
# symlink, caused passwall to vanish from defconfig. Removed 2026-07-26.)
