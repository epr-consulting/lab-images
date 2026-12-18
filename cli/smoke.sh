#!/bin/sh
# Checks the two binaries extracted from a lab-cli image: the pinned checksum
# for this architecture and the versions they report.
#   cli/smoke.sh <directory with vcluster and helm>
set -eu
dir=${1:?Pass the directory holding the extracted vcluster and helm}
case $(uname -m) in
  x86_64)
    vcluster=7d1a5402fbe349762d7eb628e46b291358dc596d4f8438fd0a177c4a3a2069d3
    helm=08026bda4abf177bb15b35828cadc47b7801483b8459d76f5181f6128cfbb213 ;;
  aarch64|arm64)
    vcluster=439f011fcac4281be423c15c07dc30f56dbbc1e74571f026a4bcd0b4b58cacc6
    helm=d2a0a5e3b25c03823bd93ab024ba8cac42b90673fb25fac796c212062cbcd262 ;;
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
