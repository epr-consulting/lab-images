#!/bin/bash
# Build-time downloads of the kubernetes-node image, run by its Dockerfile:
#   TARGETARCH=amd64 ./download.sh binaries /out
#   TARGETARCH=amd64 ./download.sh images /out
# Every file is checked against pins.sha256 (the checksum of the released
# file, by its name here) and every container image is copied by the digest in
# images.lock, so a changed upstream file or tag fails the build.
set -euo pipefail
cd "$(dirname "$0")"
. ./versions.env

step=${1:?usage: download.sh binaries|images <output directory>}
out=${2:?usage: download.sh binaries|images <output directory>}
arch=${TARGETARCH:?TARGETARCH is not set}
case "$arch" in amd64 | arm64) ;; *) echo "unsupported architecture $arch" >&2; exit 1 ;; esac
dl=$(mktemp -d)
trap 'rm -rf "$dl"' EXIT

# fetch <pinned name> <url>: download and verify, leaving the file in $dl.
fetch() {
  local name=$1 url=$2
  awk -v n="$name" '$2 == n' pins.sha256 > "$dl/$name.sum"
  [[ -s $dl/$name.sum ]] || { echo "no pin for $name" >&2; exit 1; }
  curl --fail --silent --show-error --location --retry 5 --retry-all-errors --connect-timeout 30 --max-time 600 "$url" -o "$dl/$name"
  (cd "$dl" && sha256sum --check --strict "$name.sum")
}

binaries() {
  local version name
  install -d "$out/usr/bin" "$out/usr/local/bin" "$out/opt/cni/bin" "$out/opt/cni/manifests"

  # kubeadm, kubelet and kubectl of the cluster's version go on the PATH. The
  # upgrade target's are only staged: the learner swaps them in.
  for version in "$K8S_VERSION" "$K8S_UPGRADE_VERSION"; do
    for name in kubeadm kubelet kubectl; do
      fetch "$name-$version-$arch" "https://dl.k8s.io/release/$version/bin/linux/$arch/$name"
      if [[ $version == "$K8S_VERSION" ]]; then
        install -m 0755 "$dl/$name-$version-$arch" "$out/usr/bin/$name"
      else
        install -D -m 0755 "$dl/$name-$version-$arch" "$out/opt/upgrade/$version/$name"
      fi
    done
  done

  # etcdctl and etcdutl of the etcd that kubeadm deploys, and of the upgrade's.
  for version in "$ETCD_VERSION" "$ETCD_UPGRADE_VERSION"; do
    name=etcd-$version-linux-$arch.tar.gz
    fetch "$name" "https://github.com/etcd-io/etcd/releases/download/$version/$name"
    tar -xzf "$dl/$name" -C "$dl" --strip-components=1 "etcd-$version-linux-$arch/etcdctl" "etcd-$version-linux-$arch/etcdutl"
    if [[ $version == "$ETCD_VERSION" ]]; then
      install -m 0755 "$dl/etcdctl" "$dl/etcdutl" "$out/usr/local/bin/"
    else
      install -D -m 0755 "$dl/etcdctl" "$dl/etcdutl" -t "$out/opt/upgrade/$K8S_UPGRADE_VERSION/"
    fi
    rm -f "$dl/etcdctl" "$dl/etcdutl"
  done

  name=crictl-$CRICTL_VERSION-linux-$arch.tar.gz
  fetch "$name" "https://github.com/kubernetes-sigs/cri-tools/releases/download/$CRICTL_VERSION/$name"
  tar -xzf "$dl/$name" -C "$out/usr/local/bin" crictl

  name=cni-plugins-linux-$arch-$CNI_PLUGINS_VERSION.tgz
  fetch "$name" "https://github.com/containernetworking/plugins/releases/download/$CNI_PLUGINS_VERSION/$name"
  tar -xzf "$dl/$name" -C "$out/opt/cni/bin" --no-same-owner --exclude=./README.md --exclude=./LICENSE

  # One node, so flannel's host-gw backend: no overlay device and no VXLAN
  # module on the host. The network is the pod CIDR of versions.env.
  name=kube-flannel-$FLANNEL_VERSION.yml
  fetch "$name" "https://github.com/flannel-io/flannel/releases/download/$FLANNEL_VERSION/kube-flannel.yml"
  sed -e 's|"Type": "vxlan"|"Type": "host-gw"|' -e "s|\"Network\": \"10.244.0.0/16\"|\"Network\": \"$POD_CIDR\"|" \
    "$dl/$name" > "$out/opt/cni/manifests/kube-flannel.yml"
  grep -q '"Type": "host-gw"' "$out/opt/cni/manifests/kube-flannel.yml"
  grep -q "\"Network\": \"$POD_CIDR\"" "$out/opt/cni/manifests/kube-flannel.yml"

  cks_tools
}

# The CKS tools. The upstream archives name their platform as x86_64/aarch64 (Falco,
# gVisor) or in their own way (Trivy); every file is still checked by pins.sha256.
cks_tools() {
  local name garch
  case "$arch" in amd64) garch=x86_64 ;; arm64) garch=aarch64 ;; esac
  install -d "$out/etc/kube-bench" "$out/etc/falco" "$out/usr/share/falco"

  # kube-bench with its benchmark definitions (cfg/), which it reads from /etc/kube-bench/cfg.
  name=kube-bench-$KUBE_BENCH_VERSION-linux-$arch.tar.gz
  fetch "$name" "https://github.com/aquasecurity/kube-bench/releases/download/$KUBE_BENCH_VERSION/kube-bench_${KUBE_BENCH_VERSION#v}_linux_$arch.tar.gz"
  tar -xzf "$dl/$name" -C "$out/usr/local/bin" kube-bench
  tar -xzf "$dl/$name" -C "$out/etc/kube-bench" cfg

  # Trivy: image scanning and SBOM generation. Its vulnerability database is not
  # included (it is downloaded, changes daily and cannot be pinned).
  name=trivy-$TRIVY_VERSION-linux-$arch.tar.gz
  fetch "$name" "https://github.com/aquasecurity/trivy/releases/download/$TRIVY_VERSION/trivy_${TRIVY_VERSION#v}_Linux-$([[ $arch == amd64 ]] && echo 64bit || echo ARM64).tar.gz"
  tar -xzf "$dl/$name" -C "$out/usr/local/bin" trivy

  # Falco with its default rules and the container plugin. No driver is built or
  # installed: the modern eBPF probe is inside the falco binary.
  name=falco-$FALCO_VERSION-linux-$arch.tar.gz
  fetch "$name" "https://download.falco.org/packages/bin/$garch/falco-$FALCO_VERSION-$garch.tar.gz"
  tar -xzf "$dl/$name" -C "$dl" --strip-components=1 "falco-$FALCO_VERSION-$garch/usr/bin" "falco-$FALCO_VERSION-$garch/usr/share/falco" "falco-$FALCO_VERSION-$garch/etc/falco"
  install -m 0755 "$dl/usr/bin/falco" "$dl/usr/bin/falcoctl" "$out/usr/local/bin/"
  cp -a "$dl/usr/share/falco/." "$out/usr/share/falco/"
  cp -a "$dl/etc/falco/." "$out/etc/falco/"
  rm -rf "$dl/usr" "$dl/etc"

  # gVisor: runsc, its containerd shim and their helpers; the image only registers the runtime.
  name=gvisor-$GVISOR_RELEASE-linux-$arch.tar.bz2
  fetch "$name" "https://storage.googleapis.com/gvisor/releases/release/$GVISOR_RELEASE/$garch/gvisor.tar.bz2"
  # runsc and the shim are launchers: the helpers in gvisor-bin/ go beside them.
  tar -xjf "$dl/$name" -C "$out/usr/local/bin" --no-same-owner

  cilium_manifest
}

# Cilium, the CNI that enforces NetworkPolicy: its manifest is rendered from the
# pinned chart by the pinned Helm (which stays in the build stage). One node, one
# operator, kube-proxy kept, no Hubble and no Envoy DaemonSet, nothing pulled.
cilium_manifest() {
  local name
  name=helm-$HELM_VERSION-linux-$arch.tar.gz
  fetch "$name" "https://get.helm.sh/helm-$HELM_VERSION-linux-$arch.tar.gz"
  tar -xzf "$dl/$name" -C "$dl" --strip-components=1 "linux-$arch/helm"
  name=cilium-${CILIUM_VERSION#v}.tgz
  fetch "$name" "https://helm.cilium.io/$name"
  "$dl/helm" template cilium "$dl/$name" --namespace kube-system \
    --set image.pullPolicy=IfNotPresent --set operator.image.pullPolicy=IfNotPresent \
    --set operator.replicas=1 --set ipam.mode=kubernetes --set kubeProxyReplacement=false \
    --set hubble.enabled=false --set envoy.enabled=false \
    > "$out/opt/cni/manifests/cilium.yaml"
  # The chart must name exactly the cilium group of images.lock (by tag; the manifest also carries digests).
  diff <(awk '$1 == "image:" {gsub(/"/, "", $2); sub(/@.*/, "", $2); print $2}' "$out/opt/cni/manifests/cilium.yaml" | sort -u) \
       <(awk '$3 == "cilium" {print $1}' images.lock | sort) \
    || { echo 'the rendered Cilium manifest and the cilium group of images.lock disagree' >&2; exit 1; }
}

# images: one docker-archive tarball per image, tagged with its reference, in the
# directory of its group in images.lock (current, upgrade or cni). `ctr images import` reads them at first boot.
images() {
  local ref digest group file
  while read -r ref digest group; do
    file=$(tr '/:' '__' <<< "$ref")
    install -d "$out/opt/images/$group"
    skopeo copy --retry-times 3 --override-os linux --override-arch "$arch" \
      "docker://${ref%:*}@$digest" "docker-archive:$out/opt/images/$group/$file.tar:$ref"
  done < <(grep -v -e '^#' -e '^$' images.lock)
}

case "$step" in
  binaries) binaries ;;
  images) images ;;
  *) echo "unknown step $step" >&2; exit 2 ;;
esac
