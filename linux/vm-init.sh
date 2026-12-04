#!/bin/sh
set -eu

# Kata needs an empty leaf before systemd moves PID 1 from the cgroup root.
# Missing delegation must fail the boot, never quietly run a shell instead.
test "$$" -eq 1
test "$(stat -f -c %T /sys/fs/cgroup)" = cgroup2fs
mkdir -p /sys/fs/cgroup/init
if ! test -e /dev/kmsg; then
    mknod /dev/kmsg c 1 11
fi
exec /sbin/init
