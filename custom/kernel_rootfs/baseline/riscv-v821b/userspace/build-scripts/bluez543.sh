#!/bin/bash
set -u
cd /tmp/w13 && rm -rf bluez-5.43 && tar -xf dl-bluez543/bluez-5.43.tar && cd bluez-5.43 || exit 1
./configure --host=riscv32-unknown-linux-musl CC=/home/zeno.guest/zigcc-rv32 AR=/home/zeno.guest/ar-rv32 RANLIB=true LDFLAGS=-static \
  --disable-shared --enable-static --enable-monitor --enable-tools --enable-library --disable-systemd --disable-udev --disable-obex \
  --disable-cups --disable-manpages --disable-client --disable-mesh --disable-midi --disable-sixaxis --disable-test --disable-datafiles \
  --disable-experimental --disable-threads --with-dbusconfdir=/tmp/x --with-dbussystembusdir=/tmp/x --with-dbussessionbusdir=/tmp/x \
  GLIB_CFLAGS=-I/x GLIB_LIBS=-lglib DBUS_CFLAGS=-I/x DBUS_LIBS=-ldbus > configure.log 2>&1 || { tail -20 configure.log; exit 1; }
echo "configured"
make -j4 monitor/btmon > make-btmon.log 2>&1; echo "btmon rc=$?"; grep -E "error:|Error " make-btmon.log | head -10
make -j4 tools/btmgmt > make-btmgmt.log 2>&1; echo "btmgmt rc=$?"; grep -E "error:|Error " make-btmgmt.log | head -10
ls -la monitor/btmon tools/btmgmt 2>&1
for t in monitor/btmon tools/btmgmt; do [ -f $t ] && { cp $t /tmp/w13/$(basename $t); /home/zeno.guest/zig-linux-aarch64-0.13.0/zig objcopy --strip-all $t /tmp/w13/$(basename $t) 2>/dev/null || /usr/bin/zig objcopy --strip-all $t /tmp/w13/$(basename $t); ls -la /tmp/w13/$(basename $t); file /tmp/w13/$(basename $t) 2>/dev/null; }; done
