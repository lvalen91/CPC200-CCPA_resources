#!/usr/bin/env python3
"""Regenerate patches-ours-aic8800/0003 (level-less printk -> KERN_DEBUG / KERN_ERR) for an AIC8800 tree.

    gen-aic-printk-levels.py <driver tree with the patches before 0003 applied> > 0003-....patch

Rule (iteration 5, unchanged): on every line of the files the C2Air build compiles, `printk("` becomes
`printk(KERN_DEBUG "`, or `printk(KERN_ERR "` when the line mentions fail/err/warn/invalid/timeout/not
found/cannot; `printk(MD5PINRT` (firmware checksum dumps) becomes KERN_DEBUG. Files that no profile of ours
compiles (btsdio/aic_btsdio: CONFIG_SDIO_BT=n; aicwf_usb/usb_host; aic_br_ext; rwnx_testmode;
aicwf_firmware_array; aic8800_btlpm) are left alone. The header text below is the patch description.
"""
import re, sys, pathlib, difflib

BSP = 'aic8800dc_compat.c aic8800d80_compat.c aic8800d80n_compat.c aic8800d80x2_compat.c aic_bsp_main.c aic_bsp_driver.c aicsdio.c aicsdio_txrxif.c md5.c aicwf_txq_prealloc.c aicsdio_txrxif.h aicsdio.h aic_bsp_driver.h'.split()
FDRV = '''rwnx_msg_tx.c rwnx_msg_rx.c rwnx_utils.c rwnx_cmds.c rwnx_irqs.c rwnx_cfgfile.c rwnx_strs.c rwnx_rx.c rwnx_tx.c rwnx_txq.c
rwnx_main.c rwnx_mod_params.c rwnx_mesh.c rwnx_platform.c rwnx_pci.c rwnx_dini.c rwnx_v7.c ipc_host.c rwnx_tdls.c aic_vendor.c md5.c
aicwf_compat_8800dc.c aicwf_compat_8800d80.c rwnx_wakelock.c regdb.c aic_priv_cmd.c aicwf_rx_prealloc.c sdio_host.c aicwf_txrxif.c
aicwf_sdio.c aicwf_tcp_ack.c rwnx_debugfs.c rwnx_fw_trace.c aicwf_txrxif.h rwnx_events.h aicwf_sdio.h rwnx_defs.h rwnx_utils.h'''.split()
ERRW = re.compile(r'fail|err|warn|invalid|timeout|not found|cannot', re.I)

HEADER = '''From: c2air kernel work <c2air@local>
Subject: [PATCH] aic8800: give every level-less printk a level (debug, errors stay errors)

The driver has hundreds of bare printk() calls (firmware paths, patch-table loads, state changes) that
land at MESSAGE_LOGLEVEL_DEFAULT (4) and fill dmesg and the 115200-baud console on every Wi-Fi load
(26 lines per wifi-test on the C2Air, iter5 live). Mechanical change, regenerated for the 0509 SDK tree
by src/kernel/gen-aic-printk-levels.py (the iter5-11 rule): printk(" -> printk(KERN_DEBUG " except
lines whose text mentions fail/err/warn/invalid/timeout/not found/cannot, which become KERN_ERR; the
three printk(MD5PINRT ...) firmware checksum dumps become KERN_DEBUG. The AICWFDBG() macro output
(module parameter aicwf_dbg_level) is untouched. Only the files the C2Air build compiles are touched
(no btsdio/aic_btsdio: CONFIG_SDIO_BT=n; no aicwf_usb/usb_host; no aic_br_ext, rwnx_testmode,
aicwf_firmware_array, btlpm; rwnx_debugfs/rwnx_fw_trace stay, built with AIC_DEBUGFS=1).
This pass: {debug} debug, {error} error, {md5} md5 dumps.
---
'''

def main(tree):
    tree = pathlib.Path(tree); stats = {'debug': 0, 'error': 0, 'md5': 0}; out = []
    for sub, files in (('aic8800_bsp', BSP), ('aic8800_fdrv', FDRV)):
        for f in files:
            p = tree / sub / f
            if not p.exists(): continue
            old = p.read_text().split('\n'); new = []
            for line in old:
                if 'printk("' in line and 'printk(KERN_' not in line:
                    lvl = 'KERN_ERR' if ERRW.search(line) else 'KERN_DEBUG'
                    stats['error' if lvl == 'KERN_ERR' else 'debug'] += line.count('printk("')
                    line = line.replace('printk("', f'printk({lvl} "')
                elif 'printk(MD5PINRT' in line:
                    stats['md5'] += 1; line = line.replace('printk(MD5PINRT', 'printk(KERN_DEBUG MD5PINRT')
                new.append(line)
            if new != old:
                rel = f'{sub}/{f}'
                out.append(f'diff -ruN a/{rel} b/{rel}\n')
                out += difflib.unified_diff(old, new, f'a/{rel}', f'b/{rel}', lineterm='', n=3)
                out = [l if l.endswith('\n') else l + '\n' for l in out]
    sys.stdout.write(HEADER.format(**stats) + ''.join(out))

if __name__ == '__main__':
    if len(sys.argv) != 2: sys.exit(__doc__)
    main(sys.argv[1])
