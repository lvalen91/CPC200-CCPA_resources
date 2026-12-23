#!/bin/bash
set -u
NL=/tmp/w/iw/libnl-3.12.0
export CC=/home/zeno.guest/zigcc-rv32 AR=/home/zeno.guest/ar-rv32
export CFLAGS="-Os -ffunction-sections -fdata-sections -I$NL/include" LDFLAGS="-static -s -Wl,--gc-sections -L$NL/lib/.libs" LIBNL_INC=$NL/include
cd /tmp/w13/hostapd-2.11/hostapd && sed -i "/^CONFIG_SAE=y/d;/^CONFIG_WPS=y/d" .config && make clean >/dev/null 2>&1; make -j4 hostapd hostapd_cli > make.log 2>&1; echo "hostapd rc=$?"; grep -E "error:|Error |undefined" make.log | head -8
ls -la hostapd hostapd_cli 2>&1 | awk '{print $5, $9}'
for t in hostapd hostapd_cli; do [ -f $t ] && { cp $t /tmp/w13/$t; ls -la /tmp/w13/$t | awk '{print $5, $9}'; }; done
cd /tmp/w13/wpa_supplicant-2.11/wpa_supplicant && sed -i "/^CONFIG_SAE=y/d;/^CONFIG_WPS=y/d" .config && make clean >/dev/null 2>&1; make -j4 wpa_supplicant wpa_cli > make.log 2>&1; echo "wpa_supplicant rc=$?"; grep -E "error:|Error |undefined" make.log | head -8
ls -la wpa_supplicant wpa_cli 2>&1 | awk '{print $5, $9}'
for t in wpa_supplicant wpa_cli; do [ -f $t ] && { cp $t /tmp/w13/$t; ls -la /tmp/w13/$t | awk '{print $5, $9}'; }; done
