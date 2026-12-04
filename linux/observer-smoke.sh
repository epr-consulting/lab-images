#!/bin/sh
# Run without network/capabilities. The fixture is this container's own /tmp.
set -eu
umask 022
fixture=$(mktemp -d)
racer=
trap 'if test -n "$racer"; then kill "$racer" 2>/dev/null || true; wait "$racer" 2>/dev/null || true; fi; rm -rf "$fixture"' EXIT
root="$fixture/root"
mkdir "$root"
reader=/usr/local/bin/mls-file-observer
printf original > "$root/target"
printf observer-outside > "$fixture/outside"
test "$("$reader" "$root" read /target 8)" = original
test "$("$reader" "$root" read target 8)" = original
test "$("$reader" "$root" stat target)" = '{"type":"file","mode":"0644","uid":0,"gid":0}'
ln -s /target "$root/inside-link"
test "$("$reader" "$root" read inside-link 8)" = original
test "$("$reader" "$root" stat inside-link)" = '{"type":"symlink","mode":"0777","uid":0,"gid":0}'
ln -s ../outside "$root/outward-link"
ln -s "$fixture/outside" "$root/absolute-outward-link"
mkfifo "$root/pipe"
mkdir "$root/directory"
reject() {
    if "$reader" "$root" "$@" > "$fixture/output" 2>/dev/null; then
        echo 'unexpected observation success' >&2; exit 1
    fi
    test ! -s "$fixture/output"
}
reject read outward-link 100
reject read absolute-outward-link 100
reject read ../outside 100
reject read /../outside 100
reject read pipe 100
reject read directory 100
reject read target 7
reject read target 0
reject read target 1048577
reject read target invalid
test "$("$reader" "$root" stat pipe)" = '{"type":"fifo","mode":"0644","uid":0,"gid":0}'
if "$reader" /dev read null 100 > "$fixture/output" 2>/dev/null; then exit 1; fi
test ! -s "$fixture/output"
if "$reader" /proc/self read fd/0 100 < "$fixture/outside" > "$fixture/output" 2>/dev/null; then exit 1; fi
test ! -s "$fixture/output"
# A racing directory entry may fail safely or read the in-root file. It must
# never reveal the outside sentinel, even when the symlink changes mid-lookup.
(
    while :; do
        ln -s /target "$root/next"
        mv -f "$root/next" "$root/racing"
        ln -s ../outside "$root/next"
        mv -f "$root/next" "$root/racing"
    done
) &
racer=$!
i=0
while test "$i" -lt 100; do
    if value=$("$reader" "$root" read racing 100 2>/dev/null); then
        test "$value" = original
    fi
    i=$((i + 1))
done
kill "$racer"
wait "$racer" 2>/dev/null || true
racer=
echo 'file-observer smoke passed'
