#!/usr/bin/env bash
# radio-fixture.sh QEMU BUSYBOX INITRAMFS_DIR WORKDIR  (run as `unshare -mr bash radio-fixture.sh ...`, build.sh tools-smoke)
#
# The radio scripts of the initramfs (radio-up/-down/-reset/-status, bt-test, btn-test, radio-id) run unmodified
# under qemu-riscv32 user mode on the plain-rv32 BusyBox, in a private mount namespace where the paths they touch
# are fakes: /sys (tmpfs), /proc/modules and /dev/kmsg (regular files bound over them), /tmp, /lib/modules,
# /lib/firmware and /etc (tmpfs), and /bin/sh (so every `#!/bin/sh` they exec, including each other, runs under
# the same emulated ash). insmod/rmmod/dmesg/devmem/bt-attach/hcitool/ip are stubs keeping a model of the chip:
#   - sunxi-mmc.ko binds 44021000.mmc and makes the SDIO card appear (PD11/PD17 read 1 while bound);
#   - aic8800_bsp needs the card; aic8800_fdrv needs the bsp and is what gives the BT core its firmware (the
#     0509 SDK: aicbsp_set_subsys from the fdrv's init) and logs the patch-table/firmware lines; bt-attach
#     answers "no HCI_Reset reply" (exit 3) unless the fdrv has been loaded since the last power-off;
#   - rmmod of the bsp with the fdrv loaded fails (in use); rmmod of the host drops the card and the firmware;
#   - FIX_FAIL_INSMOD=<module> makes that insmod fail (the error path of radio-up).
# What this proves: the state machine (iteration 14 contract: bt alone loads bsp + fdrv and leaves wlan0 down;
# wifi/bt down one at a time keep the modules until the last radio is down, then the chip is powered off; no
# half state), the exit codes, the /dev/kmsg marker (only this run's lines are quoted), the "(none)" and state
# lines of radio-status, bt-test as a wrapper, btn-test's 16-byte decoding and reader cleanup. What it cannot prove: anything on the
# real chip, UART or SDIO (the device checks in images/iterN/flash-notes.txt).
set -u
Q=$1; BB=$2; INIT=$3; W=$4
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $*"; }
check() { local d=$1; shift; if "$@"; then ok; else bad "$d"; fi; }   # check DESC CMD...
has() { grep -q -- "$1" "$W/out.txt"; }                                 # the last run's output contains
lacks() { ! grep -q -- "$1" "$W/out.txt"; }
dead() { ! kill -0 "$1" 2>/dev/null; }
nqemu() { pgrep -c -f "$Q" || true; }                                     # emulated processes alive (leftover readers)
mods() { awk '{printf "%s ", $1}' /proc/modules; }
wflags() { cat /sys/class/net/wlan0/flags 2>/dev/null || echo absent; }
state() { cat /tmp/radio.state 2>/dev/null || echo none; }
run() {   # run SCRIPT ARGS... -> $W/out.txt, RC
    local s=$1; shift
    PATH=$W/stubs:$W/sbin:$W/bin "$Q" "$BB" sh "$W/sbin/$s" "$@" > "$W/out.txt" 2>&1; RC=$?
    { echo "=== $s $* -> rc $RC"; cat "$W/out.txt"; } >> "$W/all.log"
}

rm -rf "$W"; mkdir -p "$W/bin" "$W/stubs" "$W/sbin" "$W/etc"
# iteration 15: src/kernel/initramfs-next/*.patch are script fixes waiting for the next kernel iteration (the
# initramfs is hashed into the build id); while that directory exists the fixture tests the patched scripts
# (FIXTURE_NO_NEXT=1: the plain tree, the negative control for the checks those patches answer)
NEXT=$(cd "$INIT/.." && pwd)/initramfs-next
if [[ -z ${FIXTURE_NO_NEXT:-} ]] && ls "$NEXT"/*.patch > /dev/null 2>&1; then
    mkdir -p "$W/stage"; cp -r "$INIT" "$W/stage/initramfs"
    for p in "$NEXT"/*.patch; do patch -s -p1 -d "$W/stage" < "$p" || { echo "pending patch $(basename "$p") does not apply"; exit 1; }; done
    INIT=$W/stage/initramfs
    echo "pending initramfs patches applied to the working copy: $(cd "$NEXT" && ls *.patch | tr '\n' ' ')"
else
    echo "testing the plain initramfs tree (no pending patches$( [[ -n ${FIXTURE_NO_NEXT:-} ]] && echo ', FIXTURE_NO_NEXT set'))"
fi
for a in $("$Q" "$BB" --list); do ln -sf "$BB" "$W/bin/$a"; done
cp "$INIT"/sbin/* "$W/sbin/"; cp "$INIT"/etc/* "$W/etc/"; chmod 755 "$W/sbin/"*   # (the initramfs list sets 0755; the work-dir copies may be 0644)
printf '#!/bin/bash\nexec "%s" "%s" sh "$@"\n' "$Q" "$BB" > "$W/sh-wrapper"; chmod +x "$W/sh-wrapper"
: > "$W/modules"; : > "$W/kmsg"; : > "$W/all.log"

# --- the private namespace: fakes over the real paths --------------------------------------------------------
mount --bind "$W/sh-wrapper" /bin/sh || { echo "cannot bind /bin/sh"; exit 1; }
mount -t tmpfs none /sys && mkdir -p /sys/bus/platform/drivers /sys/bus/sdio/devices /sys/class/net /sys/class/bluetooth /sys/class/input /sys/class/mtd
mount -t tmpfs none /tmp
# the bt-attach stub's holder: a native script NAMED bt-attach (comm and argv0 "bt-attach": what radio-status's
# `pgrep -l -x bt-attach` and radio-down's pgrep see, as the real holder on the device); SIGTERM = hci0 gone
mkdir -p "$W/holder"; printf '#!/bin/bash\ntrap "rm -rf /sys/class/bluetooth/hci0; exit 0" TERM\nwhile :; do sleep 1; done\n' > "$W/holder/bt-attach"; chmod +x "$W/holder/bt-attach"
# iteration 16: the kernel's side of the holder. However the holder dies (SIGKILL included, where its own trap
# never runs), the last close of ttyS1 detaches the H4 line discipline and unregisters hci0 (iter15 on the device:
# after `kill -9` radio-status saw no hci0). A native watcher per holder models that close; it removes hci0 only
# while hci0 still names its holder (.holder), so a later attach (radio-reset) keeps its own hci0.
cat > "$W/holder/hci-close" <<'EOF2'
#!/bin/bash
p=$1
while kill -0 "$p" 2>/dev/null && [ "$(cut -d' ' -f3 /proc/$p/stat 2>/dev/null)" != Z ]; do sleep 0.05; done
[ "$(cat /sys/class/bluetooth/hci0/.holder 2>/dev/null)" = "$p" ] && rm -rf /sys/class/bluetooth/hci0
exit 0
EOF2
chmod +x "$W/holder/hci-close"
ln -s "$W/holder" /tmp/.fix-holder
mount --bind "$W/modules" /proc/modules
mount --bind "$W/kmsg" /dev/kmsg
mount -t tmpfs none /lib/modules; KV=$("$Q" "$BB" uname -r); mkdir -p "/lib/modules/$KV"
for m in sunxi-mmc aic8800_bsp aic8800_fdrv; do : > "/lib/modules/$KV/$m.ko"; done
mount -t tmpfs none /lib/firmware; mkdir -p /lib/firmware/aic8800d80; : > /lib/firmware/aic8800d80/fw_patch_table_8800d80_u02.bin
# /etc: a copy of the host's (the host tools go through /etc/alternatives) plus the initramfs' files, bound over it
mkdir -p "$W/etc-copy"; cp -a /etc/. "$W/etc-copy/" 2>/dev/null || true
cp "$INIT"/etc/* "$W/etc-copy/"
sed -i 's|^BT_UART=.*|BT_UART=/dev/null|' "$W/etc-copy/radio.conf"   # bt-test wants a character device; the stub ignores it
mount --bind "$W/etc-copy" /etc
"$Q" "$BB" --list | grep -q '^usleep$' || printf '#!/bin/sh\nsleep 0.1\n' > "$W/stubs/usleep"
export RADIO_ID_SID="0x1234abcd 0x00000002 0xdeadbeef 0x0badf00d" RADIO_ID_ENVDEV=/nonexistent RADIO_ID_CONF=/nonexistent
# the kmsg/modules files are bound: write through the mount (no rename), the stubs do the same
WIFI_ID=$(PATH=$W/bin "$Q" "$BB" sh "$W/sbin/radio-id" wifi); BT_ID=$(PATH=$W/bin "$Q" "$BB" sh "$W/sbin/radio-id" bt)
[[ -n $WIFI_ID && -n $BT_ID ]] || { echo "radio-id gave no identity"; exit 1; }

# --- stubs --------------------------------------------------------------------------------------------------
cat > "$W/stubs/insmod" <<'EOF'
#!/bin/sh
M=/proc/modules; n=${1##*/}; n=${n%.ko}; n=$(echo "$n" | tr - _)
grep -q "^$n " $M && { echo "insmod: can't insert '$1': File exists"; exit 1; }
[ "${FIX_FAIL_INSMOD:-}" = "$n" ] && { echo "insmod: can't insert '$1': Operation not permitted"; echo "<3>$n: simulated insmod failure" >> /dev/kmsg; exit 1; }
case $n in
    sunxi_mmc)
        D=/sys/bus/platform/drivers/sunxi-mmc; mkdir -p $D/44021000.mmc; : > $D/bind; : > $D/unbind
        mkdir -p /sys/bus/sdio/devices/mmc0:ce42:1 /sys/bus/sdio/devices/mmc0:ce42:2
        echo "<6>sunxi-mmc 44021000.mmc: allocated mmc-pwrseq" >> /dev/kmsg; echo "<6>mmc0: new high speed SDIO card at address ce42" >> /dev/kmsg ;;
    aic8800_bsp)
        [ -d /sys/bus/sdio/devices/mmc0:ce42:1 ] || { echo "insmod: can't insert '$1': No such device"; exit 1; }
        echo "<7>aicbsp: aicbsp_init" >> /dev/kmsg; echo "<7>aicbsp: RELEASE_DATE:2026_0509_2195ae36" >> /dev/kmsg ;;
    aic8800_fdrv)
        grep -q '^aic8800_bsp ' $M || { echo "insmod: can't insert '$1': unknown symbol in module, or unknown parameter"; echo "<3>aic8800_fdrv: Unknown symbol aicbsp_set_subsys (err -2)" >> /dev/kmsg; exit 1; }
        mac=$(echo "$*" | sed -n 's/.*aic_mac=\([0-9a-f:]*\).*/\1/p'); [ -n "$mac" ] || mac=88:00:33:77:ab:cd
        { echo "<7>aicbsp: aicbsp_set_subsys, subsys: AIC_WIFI, state to: 1"
          echo "<6>aicbsp: bt patch version: - Apr 27 2026 19:32:28 - git da91de1"
          echo "<6>aicbsp: aicbt_patch_table_load bt btmode[5]:5"
          echo "<6>aicbsp: aicbt_patch_table_load bt uart_baud[5]:500000"
          echo "<6>aicbsp: aicbt_patch_table_load bt uart_flowctrl[5]:1"
          echo "<6>aic8800: firmware version la Jan 26 2026 19:46:13 - g9eb3c8f9"
          echo "<6>aic8800: wlan MAC $mac from aic_mac (efuse programmed, overridden)"
          echo "<6>ieee80211 phy0: custom regulatory domain 00 applied by the driver (self-managed, driver regdb)"; } >> /dev/kmsg
        mkdir -p /sys/class/net/wlan0; echo "$mac" > /sys/class/net/wlan0/address; echo down > /sys/class/net/wlan0/operstate; echo 0x1002 > /sys/class/net/wlan0/flags
        echo fw > /tmp/.fix-btfw ;;
esac
echo "$n 100000 0 - Live 0xc0000000 (O)" >> $M
EOF
cat > "$W/stubs/rmmod" <<'EOF'
#!/bin/sh
M=/proc/modules; n=$(echo "${1%.ko}" | tr - _)
grep -q "^$n " $M || { echo "rmmod: can't unload module '$n': No such file or directory"; exit 1; }
case $n in
    aic8800_bsp) grep -q '^aic8800_fdrv ' $M && { echo "rmmod: can't unload module 'aic8800_bsp': Resource temporarily unavailable"; exit 1; } ;;
    aic8800_fdrv) rm -rf /sys/class/net/wlan0; echo "<7>aicbsp: aicbsp_set_subsys, subsys: AIC_WIFI, state to: 0" >> /dev/kmsg; echo "<7>aicbsp: sdio_err:<aicwf_sdio_bustx_thread,1434>: sdio bustx thread stop" >> /dev/kmsg ;;
    sunxi_mmc) rm -rf /sys/bus/platform/drivers/sunxi-mmc /sys/bus/sdio/devices/mmc0:ce42:1 /sys/bus/sdio/devices/mmc0:ce42:2 /tmp/.fix-btfw; echo "<6>mmc0: card ce42 removed" >> /dev/kmsg ;;
esac
grep -v "^$n " $M > /tmp/.mods.new; cat /tmp/.mods.new > $M; rm -f /tmp/.mods.new
EOF
cat > "$W/stubs/dmesg" <<'EOF'
#!/bin/sh
raw=0; [ "${1:-}" = -r ] && raw=1
while IFS= read -r l; do
    case $l in "<"[0-9]">"*) lvl=${l%%>*}; lvl=${lvl#<}; txt=${l#<*>} ;; *) lvl=6; txt=$l ;; esac
    if [ $raw = 1 ]; then printf '<%s>[   10.000000] %s\n' "$lvl" "$txt"; else printf '[   10.000000] %s\n' "$txt"; fi
done < /dev/kmsg
EOF
cat > "$W/stubs/devmem" <<'EOF'
#!/bin/sh
case $1 in 0x420000a0) [ -d /sys/bus/platform/drivers/sunxi-mmc/44021000.mmc ] && echo 0x00020800 || echo 0x00000000 ;; *) echo 0x00000000 ;; esac
EOF
cat > "$W/stubs/bt-attach" <<'EOF'
#!/bin/sh
case ${1:-} in down|up) echo "bt-attach: hci${2:-0} $1"; exit 0 ;; esac
BD=; T=; D=0; PF=/tmp/bt-attach.pid
while [ $# -gt 0 ]; do case $1 in -a) BD=$2; shift ;; -t) T=$2; shift ;; -D) D=1 ;; -p) PF=$2; shift ;; -d|-b|-f|-r|-i) shift ;; esac; shift; done
echo "bt-attach: /dev/ttyS1 500000 8N1 flow=1"
[ -f /tmp/.fix-btfw ] || { echo "bt-attach: no HCI_Reset reply in 20 x 500 ms (no firmware on the BT core: radio-up loads it through the bsp; or baud/flow)"; exit 3; }
echo "bt-attach: HCI_Reset answered on try 1 (500 ms budget)"
[ -n "$BD" ] && echo "bt-attach: BD address $BD set and read back"
mkdir -p /sys/class/bluetooth/hci0; echo "${BD:-11:22:33:44:55:66}" > /sys/class/bluetooth/hci0/address
echo "bt-attach: attached as hci0, up"
if [ -n "$T" ]; then echo "bt-attach: -t over: hci0 down, port closed"; rm -rf /sys/class/bluetooth/hci0; exit 0; fi
if [ $D = 1 ]; then
    PATH=/tmp/.fix-holder:$PATH bt-attach > /dev/null 2>&1 &
    echo $! > "$PF"; echo $! > /sys/class/bluetooth/hci0/.holder; /tmp/.fix-holder/hci-close $! > /dev/null 2>&1 &
    echo "bt-attach: holder pid $(cat "$PF") ($PF); SIGTERM detaches it (hci down, then the port)"
fi
exit 0
EOF
cat > "$W/stubs/hcitool" <<'EOF'
#!/bin/sh
case "$*" in
    dev) printf 'Devices:\n\thci0\t%s\n' "$(tr a-f A-F < /sys/class/bluetooth/hci0/address 2>/dev/null)" ;;
    *0x0014*) printf '< HCI Command: ogf 0x03, ocf 0x0014, plen 0\n> HCI Event: 0x0e plen 252\n  01 14 0C 00 41 49 43 38 38 32 30 00\n' ;;
esac
EOF
cat > "$W/stubs/ip" <<'EOF'
#!/bin/sh
case "$*" in
    "link set wlan0 up") echo 0x1003 > /sys/class/net/wlan0/flags; echo down > /sys/class/net/wlan0/operstate ;;
    "link set wlan0 down") echo 0x1002 > /sys/class/net/wlan0/flags; echo down > /sys/class/net/wlan0/operstate ;;
    link) for d in /sys/class/net/*; do [ -d "$d" ] && echo "${d##*/}: flags $(cat $d/flags)"; done ;;
esac
EOF
chmod +x "$W/stubs/"*

# --- 0. the scripts parse under the emulated ash ------------------------------------------------------------
for s in "$W"/sbin/*; do "$Q" "$BB" sh -n "$s" || bad "ash -n ${s##*/}"; done; ok

# --- 1. cold `radio-up bt`: host + bsp + fdrv, wlan0 down, hci0 attached, state bt (iter13 failed here) --------
run radio-up bt
check "S1 rc 0 (got $RC)" [ $RC -eq 0 ]
check "S1 modules sunxi_mmc bsp fdrv (got: $(mods))" [ "$(mods)" = "sunxi_mmc aic8800_bsp aic8800_fdrv " ]
check "S1 wlan0 admin down (flags $(wflags))" [ "$(wflags)" = 0x1002 ]
check "S1 hci0 attached" [ -d /sys/class/bluetooth/hci0 ]
check "S1 state bt (got $(state))" [ "$(state)" = bt ]
check "S1 says BT-only state" has "wlan0 left down: BT-only state"
check "S1 host driver loaded line" has "loading the SDIO host driver sunxi-mmc"
check "S1 bt-attach got the radio-id BD address" has "BD address $BT_ID set and read back"
check "S1 wlan0 MAC = radio-id" has "wlan0 MAC $WIFI_ID = radio-id (stable)"
check "S1 BD address = radio-id" has "= radio-id (stable)"
check "S1 fdrv line carries the firmware/patch lines" has "firmware version la Jan 26 2026"
check "S1 fdrv line carries uart_baud" has "uart_baud\[5\]:500000"
check "S1 done line names the wanted set" has "wanted: bt"

# --- 2. `radio-down bt` from BT-only: everything off, no half state ------------------------------------------
HOLDER=$(cat /tmp/bt-attach.pid)
run radio-down bt
check "S2 rc 0 (got $RC)" [ $RC -eq 0 ]
check "S2 hci0 gone" [ ! -d /sys/class/bluetooth/hci0 ]
check "S2 holder gone" dead "$HOLDER"
check "S2 no modules (got: $(mods))" [ -z "$(mods)" ]
check "S2 host driver gone" [ ! -d /sys/bus/platform/drivers/sunxi-mmc ]
check "S2 state file removed" [ ! -f /tmp/radio.state ]
check "S2 host off line" has "host 44021000.mmc off with its driver: PD11=0 PD17=0"
check "S2 no error-level kernel lines" has "kernel <3>/<4> lines since start: 0/0"
check "S2 hci0 detached line" has "hci0 detached (BT core idle"

# --- 3. `radio-up wifi`: wlan0 up, no BT attach --------------------------------------------------------------
run radio-up wifi
check "S3 rc 0" [ $RC -eq 0 ]
check "S3 wlan0 up (flags $(wflags))" [ "$(wflags)" = 0x1003 ]
check "S3 no hci0" [ ! -d /sys/class/bluetooth/hci0 ]
check "S3 no bt-attach" lacks "HCI_Reset"
check "S3 state wifi" [ "$(state)" = wifi ]
check "S3 marker: one firmware line only (the buffer holds two by now)" [ "$(grep -c 'firmware version' "$W/out.txt")" = 1 ]
check "S3 marker: the fdrv line quotes exactly one firmware fragment" [ "$(grep 'aic8800_fdrv loaded' "$W/out.txt" | grep -o 'firmware version' | wc -l)" = 1 ]

# --- 4. `radio-up bt` on top: modules reused, wlan0 kept up, state both --------------------------------------
run radio-up bt
check "S4 rc 0" [ $RC -eq 0 ]
check "S4 bsp reused" has "aic8800_bsp already loaded"
check "S4 fdrv reused" has "aic8800_fdrv already loaded"
check "S4 wlan0 kept up" has "wlan0 is up from an earlier radio-up wifi (kept)"
check "S4 hci0" [ -d /sys/class/bluetooth/hci0 ]
check "S4 state both" [ "$(state)" = both ]
check "S4 baud fallback from the buffer when the fdrv was loaded earlier" has "baud 500000 flow 1"

# --- 5/6. `radio-down wifi` twice with BT up: wlan0 down, modules stay, state bt ----------------------------
run radio-down wifi
check "S5 rc 0" [ $RC -eq 0 ]
check "S5 wlan0 down (flags $(wflags))" [ "$(wflags)" = 0x1002 ]
check "S5 modules stay (got: $(mods))" [ "$(mods)" = "sunxi_mmc aic8800_bsp aic8800_fdrv " ]
check "S5 hci0 stays" [ -d /sys/class/bluetooth/hci0 ]
check "S5 state bt" [ "$(state)" = bt ]
check "S5 says modules stay for bt" has "modules stay: bt still wanted (BT-only state"
run radio-down wifi
check "S6 rc 0" [ $RC -eq 0 ]
check "S6 already down" has "wlan0 already down"
check "S6 modules stay" [ "$(mods)" = "sunxi_mmc aic8800_bsp aic8800_fdrv " ]
check "S6 state bt" [ "$(state)" = bt ]

# --- 7. `radio-down bt`: the last radio -> power off ---------------------------------------------------------
run radio-down bt
check "S7 rc 0" [ $RC -eq 0 ]
check "S7 all off" [ -z "$(mods)" ]
check "S7 state removed" [ ! -f /tmp/radio.state ]

# --- 8. both, radio-reset, radio-reset wifi ------------------------------------------------------------------
run radio-up both
check "S8 rc 0" [ $RC -eq 0 ]
check "S8 state both" [ "$(state)" = both ]
check "S8 wlan0 up" [ "$(wflags)" = 0x1003 ]
check "S8 hci0" [ -d /sys/class/bluetooth/hci0 ]
HOLDER=$(cat /tmp/bt-attach.pid)
run radio-reset
check "S8 reset rc 0" [ $RC -eq 0 ]
check "S8 reset chose both" has "radio-reset: cold start, then radio-up both"
check "S8 reset: old holder gone" dead "$HOLDER"
check "S8 reset: new holder" [ "$(cat /tmp/bt-attach.pid)" != "$HOLDER" ]
check "S8 reset: state both" [ "$(state)" = both ]
check "S8 reset: card re-detected" has "card mmc0:ce42:1 mmc0:ce42:2 after"
run radio-reset wifi
check "S8 reset wifi rc 0" [ $RC -eq 0 ]
check "S8 reset wifi: no hci0" [ ! -d /sys/class/bluetooth/hci0 ]
check "S8 reset wifi: wlan0 up" [ "$(wflags)" = 0x1003 ]
check "S8 reset wifi: state wifi" [ "$(state)" = wifi ]

# --- 9. off + radio-status -----------------------------------------------------------------------------------
run radio-down both
check "S9 rc 0" [ $RC -eq 0 ]
check "S9 off" [ -z "$(mods)" ]
run radio-status
check "S9 status rc 0" [ $RC -eq 0 ]
check "S9 status: sdio devices (none)" has "sdio devices: (none)"
check "S9 status: state off" has "== state:   off (unpowered, no modules); wanted (/tmp/radio.state): none"
check "S9 status: driver not loaded" has "driver sunxi-mmc not loaded (module)"
check "S9 status: modules none" has "== modules: none"
run radio-up bt
run radio-status
check "S9 status: bt-only" has "== state:   bt-only (hci0 attached; wlan0 down, the fdrv kept for the BT core); wanted (/tmp/radio.state): bt"
check "S9 status: modules listed" has "sunxi_mmc(100000 B, used 0)"
# iteration 15 (docs/kernel.md 9 item 33): the holder line names the pid once, with the pid file's state; the
# holder is a process named bt-attach, so pgrep sees it as on the device (iter14 printed "holder: 610610 bt-attach")
HOLDER=$(cat /tmp/bt-attach.pid)
check "S9 status: pgrep sees the holder as bt-attach" [ "$(pgrep -x bt-attach | head -n 1)" = "$HOLDER" ]
check "S9 status: holder pid once, alive (got: $(grep -o 'holder: .*' "$W/out.txt"))" has "holder: $HOLDER bt-attach (/tmp/bt-attach.pid, alive)"
check "S9 status: holder pid not doubled" lacks "holder: $HOLDER$HOLDER"
check "S9 status: the bt line names the holder pid once" [ "$(grep '^== bt:' "$W/out.txt" | grep -o "$HOLDER" | wc -l)" -eq 1 ]
# iteration 16: the device's SIGKILL negative as the device does it (iter15): the holder dies without its trap,
# the kernel's close unregisters hci0 (hci-close above), the pid file stays behind and goes stale
kill -9 "$HOLDER" 2>/dev/null; sleep 0.3
check "S9 kill -9: hci0 unregistered by the close (as on the device)" [ ! -d /sys/class/bluetooth/hci0 ]
check "S9 kill -9: the pid file stays" [ "$(cat /tmp/bt-attach.pid 2>/dev/null)" = "$HOLDER" ]
run radio-status
check "S9 status after kill -9: stale pid file reported next to no hci0 (got: $(grep '^== bt:' "$W/out.txt"))" has "== bt:      no hci0 (BT core has firmware (fdrv loaded), idle); holder: $HOLDER (/tmp/bt-attach.pid, stale: no such process)"
check "S9 status after kill -9: the pid once" [ "$(grep '^== bt:' "$W/out.txt" | grep -o "$HOLDER" | wc -l)" -eq 1 ]
check "S9 status after kill -9: state powered, nothing up" has "== state:   powered, nothing up"
check "S9 status: script line" has "== script:  $W/sbin/radio-status"
run radio-down both
check "S9 radio-down both after the stale pid file: rc 0 (got $RC)" [ $RC -eq 0 ]
check "S9 off again" [ -z "$(mods)" ]
run radio-status
check "S9 status off: no holder text on the bt line" lacks "holder:"

# --- 10. bt-test as a wrapper --------------------------------------------------------------------------------
run bt-test
check "S10 bt-test cold rc 0 (got $RC)" [ $RC -eq 0 ]
check "S10 bt-test PASS" has "RESULT: PASS (radio-up bt exit 0"
check "S10 bt-test attached hci0" [ -d /sys/class/bluetooth/hci0 ]
run bt-test
check "S10 bt-test again: attached PASS" has "RESULT: PASS (hci0 attached:"
run bt-test detach
check "S10 bt-test detach rc 0" [ $RC -eq 0 ]
check "S10 bt-test detach -> off (BT-only)" [ -z "$(mods)" ]
run bt-test raw
check "S10 bt-test raw without firmware: rc 3 (got $RC)" [ $RC -eq 3 ]
check "S10 bt-test raw without firmware: FAIL line" has "RESULT: FAIL (no firmware)"
run radio-up wifi
run bt-test raw
check "S10 bt-test raw with the fdrv loaded, hci0 detached: rc 0 (got $RC)" [ $RC -eq 0 ]
check "S10 bt-test raw PASS" has "RESULT: PASS (HCI_Reset answered, attached, hci0 down"
check "S10 bt-test raw left no hci0" [ ! -d /sys/class/bluetooth/hci0 ]
run bt-test raw
check "S10 bt-test raw twice: still fine" [ $RC -eq 0 ]
run bt-test attach
check "S10 bt-test attach = radio-up bt" has "radio-up bt: done in"
run bt-test raw
check "S10 bt-test raw with hci0 attached: refused rc 1" [ $RC -eq 1 ]
run radio-down both

# --- 11. the fdrv insmod fails: rc 3, earlier steps stay up, radio-down both cleans up ----------------------
FIX_FAIL_INSMOD=aic8800_fdrv run radio-up bt
check "S11 rc 3 (got $RC)" [ $RC -eq 3 ]
check "S11 fdrv insmod failed line" has "fdrv insmod failed"
check "S11 host + bsp stay (got: $(mods))" [ "$(mods)" = "sunxi_mmc aic8800_bsp " ]
check "S11 no state written" [ ! -f /tmp/radio.state ]
run radio-down both
check "S11 cleanup rc 0" [ $RC -eq 0 ]
check "S11 cleanup off" [ -z "$(mods)" ]
check "S11 cleanup said no hci0" has "no hci0"
check "S11 cleanup said no wlan0" has "no wlan0"
check "S11 cleanup counted the simulated <3> line? no: the marker is per run" has "kernel <3>/<4> lines since start: 0/0"

# --- 12. WIFI_UP=0: wifi wanted from the state file keeps the modules through radio-down bt -----------------
sed -i 's/^WIFI_UP=1/WIFI_UP=0/' /etc/radio.conf
run radio-up wifi
check "S12 rc 0" [ $RC -eq 0 ]
check "S12 wlan0 left down (WIFI_UP=0)" has "wlan0 left down (WIFI_UP=0"
check "S12 wlan0 down" [ "$(wflags)" = 0x1002 ]
check "S12 state wifi" [ "$(state)" = wifi ]
run radio-down bt
check "S12 radio-down bt rc 0" [ $RC -eq 0 ]
check "S12 modules stay for wifi" [ "$(mods)" = "sunxi_mmc aic8800_bsp aic8800_fdrv " ]
check "S12 says wifi still wanted" has "modules stay: wifi still wanted"
run radio-down wifi
check "S12 radio-down wifi -> off" [ -z "$(mods)" ]
sed -i 's/^WIFI_UP=0/WIFI_UP=1/' /etc/radio.conf

# --- 13. a built-in host driver: bind/unbind through sysfs (FIFOs played by a fake kernel) -------------------
D=/sys/bus/platform/drivers/sunxi-mmc; mkdir -p $D; mkfifo $D/bind $D/unbind
( while :; do
      if read -r dev < $D/bind; then mkdir -p $D/$dev /sys/bus/sdio/devices/mmc0:ce42:1 /sys/bus/sdio/devices/mmc0:ce42:2; fi
      if read -r dev < $D/unbind; then rm -rf $D/$dev /sys/bus/sdio/devices/mmc0:ce42:1 /sys/bus/sdio/devices/mmc0:ce42:2 /tmp/.fix-btfw; fi
  done ) > /dev/null 2>&1 &
FK=$!
rm -f "/lib/modules/$KV/sunxi-mmc.ko"
run radio-up both
check "S13 built-in: rc 0 (got $RC)" [ $RC -eq 0 ]
check "S13 built-in: bind used" has "binding 44021000.mmc (PD11=0 PD17=0 before)"
check "S13 built-in: modules bsp fdrv only (got: $(mods))" [ "$(mods)" = "aic8800_bsp aic8800_fdrv " ]
run radio-status
check "S13 built-in: status says built in" has "driver sunxi-mmc built in"
run radio-down both
check "S13 built-in: rc 0" [ $RC -eq 0 ]
check "S13 built-in: unbound line" has "host 44021000.mmc unbound (built-in driver)"
sleep 0.5   # the FIFO reader acts after the write returned (the real unbind is synchronous)
check "S13 built-in: device gone" [ ! -d $D/44021000.mmc ]
kill $FK 2>/dev/null; wait $FK 2>/dev/null
rm -rf $D; : > "/lib/modules/$KV/sunxi-mmc.ko"

# --- 14. btn-test: 16-byte records from a file or a split FIFO stream, EOF, timeout, no reader left -------------
EV=$W/events.bin
# The live capture (iter17 unit 2026-10-20, `dd if=/dev/input/event0 bs=24 count=4`: 4 reads of 16 B, 64 B).
# struct input_event on rv32: sec u32, usec u32, type u16, code u16, value s32, little-endian.
CAP=(10080000 44b20c00 01000001 01000000   # t=2064.832068 EV_KEY BTN_0 value 1
     10080000 44b20c00 00000000 00000000   # EV_SYN
     11080000 03460400 01000001 00000000   # t=2065.280067 EV_KEY BTN_0 value 0
     11080000 03460400 00000000 00000000)  # EV_SYN
hex2bin() { local h=$1 s=; while [[ -n $h ]]; do s+="\\x${h:0:2}"; h=${h:2}; done; printf "$s"; }
CAPHEX=$(printf %s "${CAP[@]}")
hex2bin "$CAPHEX" > "$EV"
check "S14 capture file is 64 B" [ "$(stat -c %s "$EV")" = 64 ]
L1="t=2064.832068 EV_KEY BTN_0 pressed (code 256 value 1)"
L2="t=2064.832068 EV_SYN"
L3="t=2065.280067 EV_KEY BTN_0 released (code 256 value 0), held 0.448 s"
L4="t=2065.280067 EV_SYN"
decoded() { [ "$(grep '^t=' "$W/out.txt")" = "$(printf '%s\n' "$L1" "$L2" "$L3" "$L4")" ]; }   # exactly L1..L4
BTN_DEV=$EV run btn-test 4 5
check "S14 file: rc 0 (got $RC)" [ $RC -eq 0 ]
check "S14 file: exactly the 4 decoded lines (pressed, EV_SYN, released held 0.448 s, EV_SYN)" decoded
# the same 64 B through a FIFO in pieces that cut records (5, 11, 7, 25, 16 B, 0.3 s apart): dd bs=16 gets short
# reads, the file holds partial records between pieces; only whole records may be decoded
SPLIT=$W/split.fifo; mkfifo "$SPLIT"
( exec 3> "$SPLIT"; o=0; for c in 5 11 7 25 16; do hex2bin "${CAPHEX:o*2:c*2}" >&3; o=$((o + c)); sleep 0.3; done; sleep 1 ) &
FW=$!
BTN_DEV=$SPLIT run btn-test 4 10
wait $FW 2>/dev/null
check "S14 split fifo: rc 0 (got $RC)" [ $RC -eq 0 ]
check "S14 split fifo: exactly the 4 decoded lines" decoded
# end of input inside a record: 2 records + 7 B of the third
hex2bin "${CAPHEX:0:78}" > "$W/short.bin"
BTN_DEV=$W/short.bin run btn-test 4 5
check "S14 short file: rc 1 (got $RC)" [ $RC -eq 1 ]
check "S14 short file: EOF reported with the 7-byte remainder" has "reader ended after 2 of 4 events (end of input or device gone); 7 B left over, not a whole 16-byte record"
check "S14 short file: 2 records decoded, the partial one not" [ "$(grep -c '^t=' "$W/out.txt")" = 2 ]
# negative case: the iter4-17 decoding (24-byte records: dd bs=24, hexdump '6/4', sec/tc/value = words 1/5/6) of the
# same capture: 2 "records" out of 4 events, the press is lost and a phantom release appears at t=0
OLD=$(PATH=$W/bin "$Q" "$BB" sh -c 'f=$1; o=0; while [ $((o + 24)) -le $(wc -c < $f) ]; do set -- $(dd if=$f bs=24 skip=$((o / 24)) count=1 2>/dev/null | hexdump -ve "6/4 \"%u \" \"\\n\""); echo "sec $1 type $(($5 & 0xffff)) code $(($5 >> 16)) value $6"; o=$((o + 24)); done' sh "$EV")
{ echo "=== iter4-17 24-byte decode of the capture"; echo "$OLD"; } >> "$W/all.log"
check "S14 negative: 24-byte decode = 2 garbage records ($(echo "$OLD" | tr '\n' '|'))" [ "$OLD" = "$(printf '%s\n' 'sec 2064 type 2064 code 0 value 832068' 'sec 0 type 1 code 256 value 0')" ]
FIFO=$W/silent.fifo; mkfifo "$FIFO"
Q0=$(nqemu)
BTN_DEV=$FIFO run btn-test 4 1
check "S14 fifo: rc 1 on timeout (got $RC)" [ $RC -eq 1 ]
check "S14 fifo: timeout line" has "timeout: 0 of 4 events in 1 s"
sleep 0.3; check "S14 fifo: no emulated process left behind (dd reader): $Q0 before, $(nqemu) after" [ "$(nqemu)" = "$Q0" ]
if [[ -x $W/bin/timeout ]]; then
    PATH=$W/stubs:$W/sbin:$W/bin BTN_DEV=$FIFO "$Q" "$BB" timeout 2 "$W/sbin/btn-test" 4 30 > "$W/out.txt" 2>&1; RC=$?
    { echo "=== timeout 2 btn-test -> rc $RC"; cat "$W/out.txt"; } >> "$W/all.log"
    check "S14 timeout: trap ran (rc $RC)" has "btn-test: interrupted after 0 events"
    sleep 0.3; check "S14 timeout: no emulated process left behind: $Q0 before, $(nqemu) after" [ "$(nqemu)" = "$Q0" ]
fi
check "S14 no btn-test temp file left" [ -z "$(ls /tmp/btn-test.* 2>/dev/null)" ]

# --- 15. usage / argument errors -------------------------------------------------------------------------------
run radio-up; check "S15 radio-up usage rc 1" [ $RC -eq 1 ]
run radio-down; check "S15 radio-down usage rc 1" [ $RC -eq 1 ]
run radio-reset nope; check "S15 radio-reset usage rc 1" [ $RC -eq 1 ]
run bt-test nope; check "S15 bt-test usage rc 1" [ $RC -eq 1 ]

for p in $(cat /tmp/bt-attach.pid 2>/dev/null); do kill "$p" 2>/dev/null; done
echo "radio fixture: $PASS checks passed, $FAIL failed (log: $W/all.log)"
[[ $FAIL -eq 0 ]]
