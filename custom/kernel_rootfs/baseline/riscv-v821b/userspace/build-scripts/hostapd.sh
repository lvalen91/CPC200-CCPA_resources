#!/bin/bash
set -u
NL=/tmp/w/iw/libnl-3.12.0
cd /tmp/w13 && rm -rf hostapd-2.11 && tar -xzf dl-hostapd/hostapd-2.11.tar.gz && cd hostapd-2.11/hostapd || exit 1
cat > .config <<'CFG'
CONFIG_DRIVER_NL80211=y
CONFIG_LIBNL32=y
CONFIG_IEEE80211N=y
CONFIG_IEEE80211AC=y
CONFIG_IEEE80211AX=y
CONFIG_TLS=internal
CONFIG_INTERNAL_LIBTOMMATH=y
CONFIG_CRYPTO=internal
CONFIG_CTRL_IFACE=y
CONFIG_NO_RADIUS=y
CONFIG_NO_ACCOUNTING=y
CONFIG_NO_VLAN=y
CONFIG_NO_DUMP_STATE=y
CONFIG_IPV6=y
CONFIG_SAE=y
CONFIG_WPS=y
CFG
export CC=/home/zeno.guest/zigcc-rv32 AR=/home/zeno.guest/ar-rv32 LD=/home/zeno.guest/zigcc-rv32
make -j4 CFLAGS="-Os -I$NL/include" LIBNL_INC=$NL/include LDFLAGS="-static -L$NL/lib/.libs" hostapd hostapd_cli > make.log 2>&1; echo "hostapd rc=$?"; grep -E "error:|Error |undefined" make.log | head -10
ls -la hostapd hostapd_cli 2>&1
for t in hostapd hostapd_cli; do [ -f $t ] && { /usr/bin/zig objcopy --strip-all $t /tmp/w13/$t; ls -la /tmp/w13/$t; }; done
# wpa_supplicant + wpa_cli, size measurement only
cd /tmp/w13 && rm -rf wpa_supplicant-2.11 && tar -xzf dl-wpa/wpa_supplicant-2.11.tar.gz && cd wpa_supplicant-2.11/wpa_supplicant || exit 1
cat > .config <<'CFG'
CONFIG_DRIVER_NL80211=y
CONFIG_LIBNL32=y
CONFIG_IEEE80211N=y
CONFIG_IEEE80211AC=y
CONFIG_IEEE80211AX=y
CONFIG_TLS=internal
CONFIG_INTERNAL_LIBTOMMATH=y
CONFIG_CRYPTO=internal
CONFIG_CTRL_IFACE=y
CONFIG_BACKEND=file
CONFIG_NO_CONFIG_WRITE=y
CONFIG_SAE=y
CONFIG_AP=y
CONFIG_P2P=y
CONFIG_WPS=y
CONFIG_IPV6=y
CFG
make -j4 CFLAGS="-Os -I$NL/include" LIBNL_INC=$NL/include LDFLAGS="-static -L$NL/lib/.libs" wpa_supplicant wpa_cli > make.log 2>&1; echo "wpa_supplicant rc=$?"; grep -E "error:|Error |undefined" make.log | head -10
ls -la wpa_supplicant wpa_cli 2>&1
for t in wpa_supplicant wpa_cli; do [ -f $t ] && { /usr/bin/zig objcopy --strip-all $t /tmp/w13/$t; ls -la /tmp/w13/$t; }; done
