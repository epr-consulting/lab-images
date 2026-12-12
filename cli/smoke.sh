#!/bin/sh
# Checks the two binaries extracted from a lab-cli image: the pinned checksum
# for this architecture and the versions they report.
#   cli/smoke.sh <directory with vcluster and helm>
set -eu
dir=${1:?Pass the directory holding the extracted vcluster and helm}
case $(uname -m) in
  x86_64)
    vcluster=361b9e2991576434d9479e7fbaf38ddb70d0d577126e1d12d81bdd8afbe8cd27
    helm=7742eaa4836c89a420b481002b45567005b2de76fbd318b5c0bed8ddb67a9c92 ;;
  aarch64|arm64)
    vcluster=2b43509fcb915328c4a654abb30478f6c57513c7528da60c76f00bb6ba9f99bb
    helm=6b40fff48a685c0eddfd2031dd5d15fcf7735d72b9904d9224bc290fd2e33364 ;;
  *) echo 'Unsupported architecture' >&2; exit 1 ;;
esac
echo "$vcluster  $dir/vcluster" | sha256sum -c -
echo "$helm  $dir/helm" | sha256sum -c -
# vCluster initializes a private cache even for --version.
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
test "$(HOME="$home" "$dir/vcluster" --version)" = "vcluster version 0.37.2"
test "$("$dir/helm" version --short | cut -d+ -f1)" = "v3.22.0"
echo "lab-cli smoke passed"
