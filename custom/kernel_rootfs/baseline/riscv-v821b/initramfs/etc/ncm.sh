#!/bin/sh
# /etc/ncm.sh (sourced, not run; the shebang is for build.sh's sh -n): the NCM maintenance link's runtime state
# in one place, for net-up (MODE=ncm boot) and usb-mode ncm (also after a MODE=ocbm boot, where net-up never
# ran this; docs/kernel.md 9 item 43). The caller sources /etc/usb.conf first (NCM_IP, NCM_POOL, TXQLEN,
# NCM_TX_TIMEOUT_US) and calls ncm_net once the ncm.usb0 function is bound (usb0 is registered at the first bind).
# ncm_net PREFIX: tx_timeout_us, usb0 NCM_IP/24 up, txqueuelen, /etc/udhcpd.conf from NCM_POOL, then udhcpd
# restarted on that config (a udhcpd that outlived net-down holds the old usb0's ifindex and serves nothing; a
# netns test showed it alive and silent), telnetd if not running. PREFIX starts the one status line.
ncm_net() {
    [ -w /sys/module/usb_f_ncm/parameters/tx_timeout_us ] && echo "${NCM_TX_TIMEOUT_US:-2000}" > /sys/module/usb_f_ncm/parameters/tx_timeout_us
    NCM_IP=${NCM_IP:-10.0.0.1}
    ifconfig usb0 $NCM_IP netmask 255.255.255.0 up
    [ -n "$TXQLEN" ] && ifconfig usb0 txqueuelen "$TXQLEN"
    echo "$1 usb0 mtu $(cat /sys/class/net/usb0/mtu) qmult $(cat /sys/kernel/config/usb_gadget/c2air/functions/ncm.usb0/qmult) max_segment_size $(cat /sys/kernel/config/usb_gadget/c2air/functions/ncm.usb0/max_segment_size 2>/dev/null) tx_timeout_us $(cat /sys/module/usb_f_ncm/parameters/tx_timeout_us 2>/dev/null)"
    set -- ${NCM_POOL:-10.0.0.100 10.0.0.199}
    mkdir -p /var/lib/misc
    printf 'start %s\nend %s\ninterface usb0\noption subnet 255.255.255.0\noption lease 3600\n' "$1" "$2" > /etc/udhcpd.conf
    pkill -x udhcpd; udhcpd /etc/udhcpd.conf
    pidof telnetd > /dev/null || telnetd -l /bin/sh -p 23
}
