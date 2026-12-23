# Prebuilt riscv32 (musl, static) tools for the C2Air test rootfs

All static, stripped, rv32 ilp32d. They ride in `images/iterN/rootfs-test.img` (`/bin/busybox`,
`/usr/bin/*`, `/usr/sbin/*`) and are linked into the initramfs PATH by `/init` once the test rootfs is
mounted; none of them is part of `boot.img`. Checksums: `SHA256SUMS` here (also in the image's
`SHA256SUMS`). Not built by `build.sh`; this file is the build record.

| File | Source | Compiler | Status |
|---|---|---|---|
| busybox (951,964 B, 401 applets, `busybox-1.37.0.config`) | BusyBox 1.37.0 | vendor GCC 10.4.0 `riscv32-linux-musl` (AvaotaSBC/toolchains `v821-toolchains`, the kernel's own compiler), x86_64 toolchain run under qemu-user in Lima `ccpa-build` (`~/vendor-tc`, `~/x86root`, binfmt line in `~/out-vgcc` notes of the 2026-08-17 baseline README "Toolchain") | ran on this unit under the stock kernel: 17 functional tests passed (baseline README). Has insmod/rmmod/lsmod/modprobe/depmod/modinfo, nc, md5sum/sha256sum, crc32, dd, tr, usleep, tee, cmp, stty, timeout, devmem, i2cdetect/i2cget, watchdog, hexdump, telnetd/udhcpd, ip. No flashcp applet: the separate binary below. No rfkill applet (CONFIG_RFKILL unset; the kernel has no CONFIG_RFKILL either and the AIC driver registers none: iter13 decision, docs/kernel.md 2 Radio) |
| flashcp, flash_erase, mtdinfo, mtd_debug | mtd-utils | vendor GCC (same build, baseline `tools/`) | used on this unit (baseline README) |
| hciattach (42,056 B) | `src/userspace/src/hciattach.c` (copied unchanged on 2026-10-28 from the author's carlinkit_misc/c2air_uart/src/hciattach.c, sha256 7f6e18f5...5b36; that it is the exact source of the prebuilt binary was not re-verified by rebuilding: raw termios 500000, N_HCI, H4, HCIDEVUP, hold; argument order DEV FLOW [-t SECS]) | vendor GCC | used on this unit (bt-test attach, iter3-12). Superseded for radio-up by the initramfs `bt-attach` (freestanding, readiness retries, vendor BD-address command; built by build.sh), kept for the old check |
| iw (541,404 B) | iw 6.17 + libnl 3.12.0 | zig cc 0.15.2 `riscv32-linux-musl` (Lima `ccpa-build`, `/tmp/w/iw`, docs/userspace-spec.md) | ran on the unit from iter9 on (wifi-test: `iw dev`, `iw reg get`) |
| hcitool (202,016 B) | bluez 5.87 | zig cc 0.15.2 (earlier record; the stripped binary has no `.comment` and no build script was found, so unverified) | ran on the unit (bt-test attach: `hcitool dev`) |
| tcpdump (1,137,488 B) | tcpdump 4.99.7 + libpcap 1.11.0 | zig cc 0.15.2 (earlier record; the stripped binary has no `.comment` and no build script was found, so unverified) | NOT run on hardware; `--version` under qemu-riscv32 user mode (build.sh step `tools-smoke`) |
| btmon (452,196 B) | bluez 5.43 (`bluez-5.43.tar.xz` sha256 16c9c05d...8d15, gpg-signed by Marcel Holtmann 06CA9F5D1DCF2659, kernel.org mirror), monitor/*.c + src/shared/{btsnoop,mainloop,util,queue,io-mainloop,timeout-mainloop,mgmt,hci,crypto,ecc,ringbuf,hci-crypto}.c + lib/{bluetooth,hci,sdp,uuid}.c compiled by hand (`/tmp/w13/bluez543-manual.sh` in ccpa-build), `-Os -ffunction-sections -static -s -Wl,--gc-sections` | Alpine zig 0.15.2-r0 (`/usr/bin/zig`; zig cc reports Alpine clang 20.1.8, LLD 20.1.8) via the wrapper `zigcc-rv32` (`riscv32-linux-musl`) in Lima `ccpa-build`; `.comment` of the binary confirms it. Script: `src/userspace/build-scripts/bluez543-manual.sh` | NOT run on hardware; `--version` = 5.43 under qemu-riscv32. Why 5.43: bluez >= 5.44 links btmon/btmgmt against glib (src/settings.c, monitor/att.c; btmgmt also readline through bt_shell), 5.43 is the last glib-free monitor. BT 5.x packet decoders of 2016; HCI/L2CAP/mgmt decoding is what the C2Air needs |
| btmgmt (157,932 B) | bluez 5.43 tools/btmgmt.c + src/uuid-helper.c + client/display.c, same shared/lib set, readline replaced by a no-op stub (`rl_*` symbols: the interactive prompt only) | same | NOT run on hardware; `btmgmt --help` = "btmgmt ver 5.43" and `btmgmt info` ("Unable to open mgmt_socket" without a BT core) under qemu-riscv32. Non-interactive commands only (`btmgmt info`, `power on`, `name`, `discov`, `find`, ...); the interactive shell is stubbed out. `public-addr` needs a driver set_bdaddr op that hci_uart H4 has none of: the BD address is written by bt-attach's vendor command instead |
| hostapd (673,440 B), hostapd_cli (76,548 B) | hostapd 2.11 (`hostapd-2.11.tar.gz` sha256 2b3facb6...1747a, gpg-signed by Jouni Malinen EC4AA0A991A5F2464582D52D2B6EF432EFC895FA), `.config` = f-io's `hostapd-build.config` (nl80211, libnl 3.2 API, 11n/ac/ax, internal TLS/crypto + libtommath) + CONFIG_CTRL_IFACE, NO_RADIUS/ACCOUNTING/VLAN/DUMP_STATE, IPV6; no SAE/WPS (SAE needs an EC library the internal crypto lacks: WPA2-PSK only, as the stock C2Air AP); static against the libnl 3.12.0 .a of the iw build, `-Os -ffunction-sections -static -s -Wl,--gc-sections` | Alpine zig 0.15.2-r0 via `zigcc-rv32` / `ar-rv32`, Lima `ccpa-build`; `.comment` confirms it. Script: `src/userspace/build-scripts/hostapd2.sh` (first pass `hostapd.sh`; `.config` as left: `hostapd-2.11.config`) | NOT run on hardware; `-v` = v2.11 under qemu-riscv32. The AP daemon the OCBM stack starts (ccpa_custom c2air/tools/c2air_ap_up.sh: `hostapd -B /tmp/hostapd.conf` + udhcpd), so the kernel baseline ships it; hostapd_cli is its control tool |
| (QEMU only) qemu-only/busybox-1.36.1-rescue-zig (358,432 B, 70 applets, `qemu-only/busybox-1.36.1-rescue.config`; sha256 2949bdef6a21f8c6...4144333c) | BusyBox 1.36.1 (busybox.net tarball, sha256 b8cc24c9...47de314 = f-io's pin), f-io's rescue config exactly (their build-userspace.sh step 2b: allnoconfig + STATIC + RESCUE_APPLETS, read from the reference copy of that script): `qemu-only/build-busybox-1.36.1-rescue.sh` | zig wrapper `zigcc-rv32` (zig version not verified: the earlier text said 0.13.0, but the wrapper calls `/usr/bin/zig`, which is 0.15.2 in the VM; the binary was not inspected), Lima `ccpa-build` (`/tmp/w20/bb`), plain rv32gc | Never on the unit. Stands in for f-io's Andes-built rescue BusyBox (reference/fio-livi-link/release-v9.4.0/extracted/bin/busybox, 312,908 B) in the init-order harness (iter20, docs/kernel.md C67): the same 70 applet names in the same table and the same mount option table (`ro`, `rw`, `remount` only: no FEATURE_MOUNT_FLAGS, so any other -o option goes to the file system as data) in both binaries; no FEATURE_FANCY_ECHO (`echo -n` prints -n). busybox-1.38.0-zig (defconfig) keeps the test-rootfs role |
| (not shipped) wpa_supplicant (1,311,552 B), wpa_cli (108,876 B) | wpa_supplicant 2.11 (sha256 912ea06f...fc0a, same key), nl80211 + internal crypto, AP/P2P, no SAE/WPS | same | built for the size question only: the C2Air is an AP (wireless CarPlay/AA hand-off), no station-mode user in the stack, and wpa_cli only talks to wpa_supplicant. images/iter13/optional-tools/ carries both for a session |

## Pinned upstream sources (computed 2026-10-28)

Each archive was downloaded from the URL given into a scratch directory outside the repository and hashed with
sha256 on 2026-10-28. "Signature" says what was checked: GPG signatures were verified against keys fetched from
public keyservers (keys.openpgp.org, keyserver.ubuntu.com) into an empty keyring, so the result is "good
signature by key X", with no independent web-of-trust check of the key. Where the upstream publishes a checksum
file, it was compared.

| Package | Version | URL | sha256 | Signature or published checksum |
|---|---|---|---|---|
| BusyBox | 1.37.0 | https://busybox.net/downloads/busybox-1.37.0.tar.bz2 | 3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4 | published .sha256 matches; GPG good, key C9E9416F76E610DBD09D040F47B70C55ACC9965B (Denis Vlasenko) |
| BusyBox (QEMU-only rescue) | 1.36.1 | https://busybox.net/downloads/busybox-1.36.1.tar.bz2 | b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314 | equals the pin recorded above and in f-io's script; signature not checked |
| mtd-utils | 2.2.1 (see note) | https://infraroot.at/pub/mtd/mtd-utils-2.2.1.tar.bz2 | f7ae20b2eb79ee83441468f0b99d897024cd96ff853eea59106fb1952065c803 | GPG good, key 13063F723C9E584AEACD5B9BBCE5DC3C741A02D1 (David Oberhollenzer) |
| iw | 6.17 | https://www.kernel.org/pub/software/network/iw/iw-6.17.tar.xz | 7d182e498289ab39b257da6780d562e415377107f50358ee5b55b8cfe40b1e33 | kernel.org .sign (over the uncompressed tar) GPG good, key A5E03CB13B3733C48DDA1478D74AA23BCB0F6800 (Johannes Berg) |
| libnl | 3.12.0 | https://github.com/thom311/libnl/releases/download/libnl3_12_0/libnl-3.12.0.tar.gz | fc51ca7196f1a3f5fdf6ffd3864b50f4f9c02333be28be4eeca057e103c0dd18 | published .sha256sum matches; no signature file at that release |
| bluez | 5.87 | https://www.kernel.org/pub/linux/bluetooth/bluez-5.87.tar.xz | 26bdcf2cebd7310c6f598850606b037ef0c515fe6608ebc54d22c50c4c32b35f | kernel.org .sign GPG good, key 06CA9F5D1DCF2659 (Marcel Holtmann) |
| bluez | 5.43 | https://www.kernel.org/pub/linux/bluetooth/bluez-5.43.tar.xz | 16c9c05d2a1da644ce3570d975ada3643d2e60c007a955bac09c0a0efeb58d15 | kernel.org .sign GPG good, same key; the earlier prefix pin matches |
| hostapd | 2.11 | https://w1.fi/releases/hostapd-2.11.tar.gz | 2b3facb632fd4f65e32f4bf82a76b4b72c501f995a4f62e330219fe7aed1747a | GPG good, key EC4AA0A991A5F2464582D52D2B6EF432EFC895FA (Jouni Malinen); the earlier prefix pin matches |
| wpa_supplicant (not shipped) | 2.11 | https://w1.fi/releases/wpa_supplicant-2.11.tar.gz | 912ea06f74e30a8e36fbb68064d6cdff218d8d591db0fc5d75dee6c81ac7fc0a | GPG good, same key; the earlier prefix pin matches |
| tcpdump | 4.99.7 | https://www.tcpdump.org/release/tcpdump-4.99.7.tar.gz | 8be364e28d3b745ef1459b385cd2f4bc0e1ebad7a5d2ebdf70071d6c9b5b9a54 | GPG good, key 1F166A5742ABB9E0249A8D30E089DEF1D9C15D0D (The Tcpdump Group package signing key) |
| libpcap | 1.11.0 | https://www.tcpdump.org/release/libpcap-1.11.0.tar.xz | 9237f5bae9dcf3a91823d9963ec43b7c0e2e3374ef2ad57d92c8cd39530f4723 | GPG good, same key |

Notes.
- mtd-utils version: the four binaries (flash_erase, flashcp, mtdinfo, mtd_debug) carry the string "2.2.1" next to
  "(mtd-utils)" (flash_erase, flashcp, mtdinfo; mtd_debug has no version string). The version of the tarball
  actually built was not recorded in any build log found, so 2.2.1 is inferred from the binaries and not otherwise
  confirmed.
- dropbear is not shipped (docs/userspace-spec.md, decision D3); no source is pinned for it.
- Compiler strings read from the `.comment` section of the shipped binaries on 2026-10-28: flashcp, flash_erase,
  mtdinfo, mtd_debug and hciattach: "GCC: (GNU) 10.4.0". btmon, btmgmt, hostapd and hostapd_cli: "Linker: LLD
  20.1.8" and "Alpine clang version 20.1.8". Resolved 2026-10-28 from the build VM (see
  `src/userspace/build-scripts/INDEX.txt`, "COMPILER FINDING"): every script and wrapper calls `/usr/bin/zig`, the
  Alpine package zig 0.15.2-r0 (clang/LLD 20.1.8), not zig 0.13.0 (clang 18.1.6, present in the VM but called by no
  script; only the superseded `bluez543.sh` mentions it, for objcopy). So btmon, btmgmt, hostapd, hostapd_cli,
  wpa_supplicant, wpa_cli and the unstripped iw were built with zig cc 0.15.2 through the wrappers `zigcc-rv32` and
  `ar-rv32`. The shipped, stripped iw, hcitool, tcpdump and busybox binaries have no `.comment` section, so their
  compiler is unresolved: it is not recoverable from the binary, and for iw the build script was not recorded (only
  its logs). The mtd-utils binaries and hciattach do carry "GCC: (GNU) 10.4.0" in this repository's copies (parsed
  from the ELF section headers; INDEX.txt's statement that they have none was not carried over), which is consistent
  with the vendor GCC but does not prove which archive built them; their build records are still missing.
- The zig used is the Alpine package zig-0.15.2-r0 of the build VM; it was not downloaded and is not hash-pinned here.
- Wrapper and build scripts keep absolute home paths of the build VM user (for example the CC/AR wrapper paths) exactly as recovered, so that they stay byte-identical to the originals.
- Build scripts: hciattach.c is in `src/userspace/src/`; the VM build scripts, wrappers, `.config` files and iw logs
  are in `src/userspace/build-scripts/` (index and compiler finding in its `INDEX.txt`). Missing: the iw driver script
  (only the three logs exist) and the build records of busybox, mtd-utils, hcitool and tcpdump.

Why two compilers: a zig build of BusyBox once passed every applet-presence check and then segfaulted
in `awk` (baseline README; ccpa_custom/c2air/README), so BusyBox is the vendor-GCC build. The vendor
GCC emits Andes-only instructions (SIGILL under qemu-riscv32: proven with this busybox), so it cannot be
smoke-tested in QEMU; the zig builds are plain rv32gc and can, but carry the zig caveat. Rebuilding iw/
hcitool/tcpdump with the vendor GCC is the clean next step once the ccpa-build binfmt setup is scripted
(register with `\x`-escaped magic, never raw bytes: a raw NUL truncates the magic to the first 7 bytes
and binfmt_misc then matches every 64-bit ELF, breaking the VM until reboot).
