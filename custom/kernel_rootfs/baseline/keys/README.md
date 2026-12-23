# Bench SSH key

`ocbm-bench-dev.pub` is the public half of the project owner's test and debug key, made only for these isolated
boards (they do not face the internet). `baseline/build.sh` bakes it into the rootfs and the recovery initramfs
when `AUTHORIZED_KEYS` is not set, so a freshly flashed unit admits it from the first boot.

Developers: replace it with your own. Build with `AUTHORIZED_KEYS=<your .pub>`, or add yours on the unit with
`persist add-key FILE`. Images you distribute should carry your key, not this one. The private key is not in this
repository.
