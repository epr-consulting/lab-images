#!/bin/sh
# Contents check works without privileges. Runtime check belongs in a Kata Pod,
# never a privileged Docker container on a CI runner.
set -eu
case "${1:-}" in
    contents)
        test -x /sbin/init
        test -x /usr/bin/systemctl
        test -x /usr/bin/dbus-daemon
        test -x /usr/local/sbin/mylabskills-vm-init
        test ! -s /etc/machine-id
        test "$(readlink /var/lib/dbus/machine-id)" = /etc/machine-id
        test -s /etc/ld.so.cache
        test -s /var/lib/systemd/catalog/database
        for scope in /etc /var; do
            test -s "$scope/.updated"
            test ! /usr -nt "$scope/.updated"
        done
        if command -v dockerd >/dev/null 2>&1; then
            jq -e '. == {"storage-driver":"vfs"}' /etc/docker/daemon.json
            systemctl is-enabled --quiet docker.service
            systemctl is-enabled --quiet containerd.service
            dockerd --version
            docker buildx version
            docker compose version
        fi
        ;;
    runtime)
        test "$(cat /proc/1/comm)" = systemd
        test "$(stat -f -c %T /sys/fs/cgroup)" = cgroup2fs
        test -c /dev/kmsg
        test -s /etc/machine-id
        # A transient service proves the manager actually starts services.
        systemd-run --quiet --wait --pipe /usr/bin/printf 'mylabskills-systemd-ok\n'
        if command -v dockerd >/dev/null 2>&1; then
            systemctl is-active --quiet docker.service
            docker info --format '{{.Driver}}' | grep -qx vfs
            docker info --format '{{.ServerVersion}}'
        fi
        ;;
    *) echo 'usage: linux-vm-smoke contents|runtime' >&2; exit 2 ;;
esac
