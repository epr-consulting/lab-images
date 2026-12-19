#!/bin/bash
# Smoke test of the lab-kubernetes-node image:
#   kubernetes-node-smoke contents   what the image holds, without privileges
#   kubernetes-node-smoke runtime    the running node (a Sysbox Pod, systemd as PID 1)
#   kubernetes-node-smoke upgrade    runtime, then kubeadm upgrade apply to the staged version
# The three-node smoke (tests/three-node-smoke.sh) drives these on a cluster of Pods:
#   kubernetes-node-smoke nodes <n> [version]   n nodes Ready, all of one version
#   kubernetes-node-smoke upgrade-control-plane the upgrade of this control plane
#   kubernetes-node-smoke upgrade-node          the upgrade of a joined node (after the control plane)
#   kubernetes-node-smoke kube-bench            kube-bench on this node, results as JSON
# `contents` runs in CI under `--network none --cap-drop ALL`. `runtime` and
# `upgrade` need the Pod's contract (Sysbox, hostUsers: false); CI cannot run
# them, and they must never be run in a privileged runc container. `upgrade`
# changes the cluster: run it in a Pod you throw away. The tests use generic
# sample data only: no lab content.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }
set -a
. /etc/mls/node.env
set +a
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Tags of the images in the tarballs of one group, sorted.
tarball_tags() {
  local tarball
  for tarball in /opt/images/"$1"/*.tar; do
    tar -xOf "$tarball" manifest.json | jq -r '.[].RepoTags[]'
  done | sort
}
# The images kubeadm of the given version deploys, sorted.
kubeadm_images() { "$1" config images list --kubernetes-version "$2" | sort; }

contents() {
  . /etc/os-release
  [[ $ID == ubuntu && $VERSION_ID == 24.04 ]] || fail 'The base is not Ubuntu 24.04'
  [[ $(id -u) == 0 && $HOME == /root && $PWD == /root ]] || fail 'The learner is not root in /root'
  [[ $(readlink /sbin/init) == ../lib/systemd/systemd ]] || fail "/sbin/init is $(readlink /sbin/init)"

  # The tools of the machine.
  for tool in kubeadm kubelet kubectl crictl etcdctl etcdutl ctr containerd runc jq vim curl openssl iptables conntrack socat mls-wait-cluster mls-join-worker mls-join-info kubernetes-node-qualify \
    kube-bench trivy falco falcoctl runsc containerd-shim-runsc-v1 apparmor_parser aa-status; do
    command -v "$tool" > /dev/null || fail "$tool is missing"
  done
  [[ -x /opt/cni/bin/bridge && -x /opt/cni/bin/host-local && -x /opt/cni/bin/portmap && -x /opt/cni/bin/loopback ]] || fail 'CNI plugins are missing'
  [[ -s /opt/cni/manifests/kube-flannel.yml ]] || fail 'The CNI manifest is missing'

  # The CKS tools, at their pinned versions. No Helm: it only renders Cilium at build time.
  [[ $(kube-bench version) == "${KUBE_BENCH_VERSION#v}" ]] || fail "kube-bench is $(kube-bench version)"
  [[ $(trivy --version | head -n 1) == "Version: ${TRIVY_VERSION#v}" ]] || fail "trivy is $(trivy --version | head -n 1)"
  [[ $(falco --version | head -n 1) == *"$FALCO_VERSION"* ]] || fail "falco is $(falco --version | head -n 1)"
  falcoctl version > /dev/null || fail 'falcoctl does not run'
  [[ $(runsc --version | head -n 1) == "runsc version release-$GVISOR_RELEASE" ]] || fail "runsc is $(runsc --version | head -n 1)"
  containerd-shim-runsc-v1 --help > /dev/null 2>&1 || containerd-shim-runsc-v1 -h > /dev/null 2>&1 || fail 'the gVisor containerd shim does not run'
  [[ -s /etc/kube-bench/cfg/config.yaml && -s /etc/kube-bench/cfg/cis-1.12/master.yaml ]] || fail 'kube-bench has no benchmark definitions'
  [[ -s /etc/falco/falco.yaml && -s /etc/falco/falco_rules.yaml && -s /usr/share/falco/plugins/libcontainer.so ]] || fail 'Falco has no configuration, rules or container plugin'
  falco --validate /etc/falco/falco_rules.yaml > /dev/null 2>&1 || fail 'the default Falco rules do not validate'
  ! command -v helm > /dev/null || fail 'Helm is in the image'
  apparmor_parser --version > /dev/null || fail 'apparmor_parser does not run'
  # Trivy writes an SBOM of a directory with no network and no vulnerability database.
  mkdir "$scratch/sbom" && echo 'sample' > "$scratch/sbom/file.txt"
  trivy fs --quiet --skip-db-update --skip-java-db-update --offline-scan --scanners license --format cyclonedx --output "$scratch/sbom.json" "$scratch/sbom" \
    && jq -e '.bomFormat == "CycloneDX"' "$scratch/sbom.json" > /dev/null || fail 'trivy cannot write an SBOM offline'
  grep -q "runtimes.runsc\]" /etc/containerd/config.toml && grep -q "io.containerd.runsc.v1" /etc/containerd/config.toml || fail 'containerd does not register gVisor'

  # One Kubernetes version on the PATH, and the next one staged, not installed.
  [[ $(kubeadm version -o short) == "$K8S_VERSION" ]] || fail "kubeadm is $(kubeadm version -o short)"
  [[ $(kubectl version --client -o json | jq -r .clientVersion.gitVersion) == "$K8S_VERSION" ]] || fail 'kubectl is not the pinned version'
  [[ $(kubelet --version) == "Kubernetes $K8S_VERSION" ]] || fail "kubelet is $(kubelet --version)"
  staged=/opt/upgrade/$K8S_UPGRADE_VERSION
  [[ $(ls "$staged" | tr '\n' ' ') == 'etcdctl etcdutl kubeadm kubectl kubelet ' ]] || fail "$staged holds $(ls "$staged" | tr '\n' ' ')"
  [[ $(ls /opt/upgrade | tr '\n' ' ') == "$K8S_UPGRADE_VERSION " ]] || fail "/opt/upgrade holds $(ls /opt/upgrade | tr '\n' ' ')"
  [[ $("$staged/kubeadm" version -o short) == "$K8S_UPGRADE_VERSION" ]] || fail 'The staged kubeadm is not the upgrade version'
  [[ $("$staged/kubelet" --version) == "Kubernetes $K8S_UPGRADE_VERSION" ]] || fail 'The staged kubelet is not the upgrade version'
  [[ $("$staged/kubectl" version --client -o json | jq -r .clientVersion.gitVersion) == "$K8S_UPGRADE_VERSION" ]] || fail 'The staged kubectl is not the upgrade version'

  # etcdctl is the etcd that kubeadm deploys, and the staged one is the upgrade's.
  current_etcd=$(kubeadm_images kubeadm "$K8S_VERSION" | sed -n 's|^registry.k8s.io/etcd:\(.*\)-0$|v\1|p')
  upgrade_etcd=$(kubeadm_images "$staged/kubeadm" "$K8S_UPGRADE_VERSION" | sed -n 's|^registry.k8s.io/etcd:\(.*\)-0$|v\1|p')
  [[ $current_etcd == "$ETCD_VERSION" && $upgrade_etcd == "$ETCD_UPGRADE_VERSION" ]] || fail "versions.env names etcd $ETCD_VERSION and $ETCD_UPGRADE_VERSION, kubeadm deploys $current_etcd and $upgrade_etcd"
  [[ $(etcdctl version | head -n 1) == "etcdctl version: ${ETCD_VERSION#v}" ]] || fail 'etcdctl is not the etcd version of kubeadm'
  [[ $(etcdutl version | head -n 1) == "etcdutl version: ${ETCD_VERSION#v}" ]] || fail 'etcdutl is not the etcd version of kubeadm'
  [[ $("$staged/etcdctl" version | head -n 1) == "etcdctl version: ${ETCD_UPGRADE_VERSION#v}" ]] || fail 'The staged etcdctl is not the upgrade etcd version'
  [[ $(crictl --version) == "crictl version $CRICTL_VERSION" ]] || fail 'crictl is not the pinned version'

  # The baked images are exactly what kubeadm lists for each version, plus the
  # pod network's, which the bundled manifest names.
  [[ $(tarball_tags current) == "$(kubeadm_images kubeadm "$K8S_VERSION")" ]] || fail "/opt/images/current does not match kubeadm's list for $K8S_VERSION"
  [[ $(tarball_tags upgrade) == "$(kubeadm_images "$staged/kubeadm" "$K8S_UPGRADE_VERSION")" ]] || fail "/opt/images/upgrade does not match kubeadm's list for $K8S_UPGRADE_VERSION"
  [[ $(tarball_tags cni) == "$(awk '$1 == "image:" {print $2}' /opt/cni/manifests/kube-flannel.yml | sort -u)" ]] || fail '/opt/images/cni does not match the images of the CNI manifest'
  # Cilium enforces NetworkPolicy (flannel does not): its images are baked, in a
  # group that mls-cluster-init loads only when /etc/mls/cni says cilium, and they are exactly the manifest's.
  [[ $(tarball_tags cilium) == "$(awk '$1 == "image:" {gsub(/"/, "", $2); sub(/@.*/, "", $2); print $2}' /opt/cni/manifests/cilium.yaml | sort -u)" ]] || fail '/opt/images/cilium does not match the images of the Cilium manifest'
  grep -q "cilium-operator" /opt/cni/manifests/cilium.yaml || fail 'The Cilium manifest has no operator'
  [[ $(ls /opt/images | tr '\n' ' ') == 'cilium cni current upgrade ' ]] || fail "/opt/images holds $(ls /opt/images | tr '\n' ' ')"
  [[ $PAUSE_IMAGE == "$(kubeadm_images kubeadm "$K8S_VERSION" | grep /pause:)" ]] || fail 'versions.env names another pause image than kubeadm'
  grep -q "\"Type\": \"host-gw\"" /opt/cni/manifests/kube-flannel.yml || fail 'The CNI manifest is not host-gw'
  grep -q "\"Network\": \"$POD_CIDR\"" /opt/cni/manifests/kube-flannel.yml || fail 'The CNI manifest has another pod CIDR'

  # containerd: overlayfs, the systemd cgroup driver and the pause image.
  containerd config dump > "$scratch/containerd.toml"
  grep -qx "\s*SystemdCgroup = true" "$scratch/containerd.toml" || fail 'containerd does not use the systemd cgroup driver'
  grep -q "snapshotter = 'overlayfs'" "$scratch/containerd.toml" || fail 'containerd does not use the overlayfs snapshotter'
  grep -q "sandbox = '$PAUSE_IMAGE'" "$scratch/containerd.toml" || fail 'containerd has another sandbox image'
  [[ $(containerd --version | awk '{print $3}') == v2.* ]] || fail "unexpected containerd: $(containerd --version)"

  # systemd boots into the cluster's services.
  for unit in /usr/lib/systemd/system/kubelet.service /usr/lib/systemd/system/mls-cluster-init.service /usr/lib/systemd/system/containerd.service; do
    systemd-analyze verify "$unit" || fail "$unit does not verify"
  done
  for unit in containerd kubelet mls-cluster-init; do
    systemctl is-enabled --quiet "$unit.service" || fail "$unit.service is not enabled"
  done
  [[ $(systemctl is-enabled systemd-udevd.service) == masked ]] || fail 'systemd-udevd is not masked'
  [[ -f /etc/systemd/system/kubelet.service.d/10-kubeadm.conf || -f /usr/lib/systemd/system/kubelet.service.d/10-kubeadm.conf ]] || fail 'kubelet has no kubeadm drop-in'
  [[ ! -s /etc/machine-id ]] || fail 'The image has a machine ID'
  test -s /etc/ld.so.cache && test -s /var/lib/systemd/catalog/database || fail 'The image-time caches are missing'
  bash -n /usr/local/sbin/mls-cluster-init && bash -n /usr/local/bin/mls-wait-cluster && bash -n /usr/local/bin/mls-join-worker && bash -n /usr/local/bin/mls-join-info && bash -n /usr/local/bin/kubernetes-node-qualify

  # The image carries no cluster state, no credential and no outer cluster token.
  [[ ! -e /var/run/secrets && ! -e /run/secrets/kubernetes.io && ! -e /root/.kube && ! -e /etc/kubernetes && ! -e /var/lib/mls ]] || fail 'The image holds cluster state or secrets'
  [[ -z $(env | grep '^KUBERNETES_' || true) ]] || fail 'KUBERNETES_* variables are set'
  [[ -z $(awk -F: '$3 >= 1000 && $3 < 65534' /etc/passwd) ]] || fail 'The image has a human user'
  for dir in /home /srv /mnt /media /workspace; do
    [[ ! -e $dir || -z $(ls -A "$dir") ]] || fail "$dir is not empty"
  done

  # mls-wait-cluster: a Ready node, a node that is not, and no cluster at all,
  # against a stub kubectl that prints a node list.
  stub=$scratch/stub
  mkdir "$stub"
  printf '%s\n' '#!/bin/sh' 'cat "$MLS_STUB_NODES"' > "$stub/kubectl"
  chmod +x "$stub/kubectl"
  : > "$scratch/kubeconfig"
  nodes() { printf '{"items":[{"status":{"conditions":[{"type":"MemoryPressure","status":"False"},{"type":"Ready","status":"%s"}]}}]}\n' "$1" > "$scratch/nodes.json"; }
  wait_cluster() { PATH=$stub:$PATH MLS_STUB_NODES=$scratch/nodes.json KUBECONFIG=$scratch/kubeconfig mls-wait-cluster "$@" 2> /dev/null; }
  nodes True
  wait_cluster 3 || fail 'mls-wait-cluster does not accept a Ready node'
  nodes False
  ! wait_cluster 3 || fail 'mls-wait-cluster accepts a node that is not Ready'
  echo '{"items":[]}' > "$scratch/nodes.json"
  ! wait_cluster 1 || fail 'mls-wait-cluster accepts a cluster without nodes'
  rc=0
  KUBECONFIG=$scratch/missing mls-wait-cluster 1 2> /dev/null || rc=$?
  [[ $rc == 1 ]] || fail "mls-wait-cluster without a kubeconfig exits $rc, not 1"
  rc=0
  mls-wait-cluster soon 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "mls-wait-cluster with a bad argument exits $rc, not 2"

  # mls-join-worker refuses bad arguments and a node that is not a worker, without
  # touching anything. (Joining itself needs a cluster: tests/three-node-smoke.sh.)
  good_token=abcdef.0123456789abcdef
  good_hash=sha256:$(printf '0%.0s' $(seq 64))
  rc=0
  mls-join-worker 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "mls-join-worker without arguments exits $rc, not 2"
  rc=0
  mls-join-worker 10.0.0.1 "$good_token" "$good_hash" 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "mls-join-worker with an endpoint without a port exits $rc, not 2"
  rc=0
  mls-join-worker 10.0.0.1:6443 token "$good_hash" 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "mls-join-worker with a bad token exits $rc, not 2"
  rc=0
  mls-join-worker 10.0.0.1:6443 "$good_token" sha256:abc 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "mls-join-worker with a bad hash exits $rc, not 2"
  rc=0
  mls-join-worker 10.0.0.1:6443 "$good_token" "$good_hash" 2> /dev/null || rc=$?
  [[ $rc == 1 ]] || fail "mls-join-worker on a control-plane node exits $rc, not 1"
  rc=0
  mls-join-info 2> /dev/null || rc=$?
  [[ $rc == 1 ]] || fail "mls-join-info without a cluster exits $rc, not 1"
  # The qualification lists its checks without a cluster, and refuses an unknown one.
  [[ $(kubernetes-node-qualify list | cut -f1 | tr '\n' ' ') == 'provenance offline-inputs apparmor-kernel apparmor-pod seccomp-kernel seccomp-pod falco gvisor cilium-agent cilium-policy ' ]] || fail 'kubernetes-node-qualify lists other checks'
  rc=0
  kubernetes-node-qualify run no-such-check 2> /dev/null || rc=$?
  [[ $rc == 2 ]] || fail "kubernetes-node-qualify with an unknown check exits $rc, not 2"
  # The Falco rule of the qualification is valid.
  sed -n "/^- rule: mls qualify marker/,/^RULES$/p" /usr/local/bin/kubernetes-node-qualify | grep -v '^RULES$' > "$scratch/qualify-rule.yaml"
  falco --validate "$scratch/qualify-rule.yaml" > /dev/null 2>&1 || fail 'the qualification Falco rule does not validate'

  { du -sh /usr /opt /var 2> /dev/null || true; } | tr '\n' ' '
  echo
  echo 'kubernetes-node-smoke contents: ok'
}

# Waits for the first-boot service, which is active once the node is Ready.
cluster_up() {
  [[ $(cat /proc/1/comm) == systemd ]] || fail "PID 1 is $(cat /proc/1/comm), not systemd"
  [[ $(stat -f -c %T /sys/fs/cgroup) == cgroup2fs ]] || fail 'cgroup v2 is not mounted'
  [[ ! -e /var/run/secrets/kubernetes.io/serviceaccount/token ]] || fail 'The outer cluster token is mounted'
  mls-wait-cluster 300
  systemctl is-active --quiet mls-cluster-init.service || fail 'mls-cluster-init is not active'
  export KUBECONFIG=/root/.kube/config
}

runtime() {
  cluster_up
  [[ $(kubectl get nodes -o name | wc -l) == 1 ]] || fail 'There is not exactly one node'
  [[ -z $(kubectl get nodes -o jsonpath='{.items[0].spec.taints}') ]] || fail 'The node is tainted'
  [[ $(kubectl version -o json | jq -r .serverVersion.gitVersion) == "$K8S_VERSION" ]] || fail 'The API server is not the pinned version'
  # The control plane runs, from the baked images (nothing can be pulled).
  kubectl wait --for=condition=Ready pod --all --namespace kube-system --timeout=300s
  cni=flannel
  [[ -s /etc/mls/cni ]] && cni=$(tr -d '[:space:]' < /etc/mls/cni)
  [[ $cni == flannel ]] && cni_namespace=kube-flannel || cni_namespace=kube-system
  kubectl wait --for=condition=Ready pod --all --namespace "$cni_namespace" --timeout=300s
  [[ $(crictl images -o json | jq -r '[.images[].repoTags[]] | length') -ge 16 ]] || fail 'The baked images are not all in containerd'
  # A workload schedules on the control-plane node and starts from a baked image.
  kubectl run mls-smoke --image="$PAUSE_IMAGE" --image-pull-policy=IfNotPresent --restart=Never
  kubectl wait --for=condition=Ready pod/mls-smoke --timeout=120s
  kubectl delete pod mls-smoke --wait=true
  # No token of the outer cluster reached the node's processes.
  for pid in $(pidof kubelet containerd); do
    [[ -z $(tr '\0' '\n' < "/proc/$pid/environ" | grep '^KUBERNETES_SERVICE' || true) ]] || fail "process $pid has the outer cluster's service variables"
  done
  # Reboot-safe: a second run of the service does nothing.
  systemctl restart mls-cluster-init.service
  systemctl is-active --quiet mls-cluster-init.service || fail 'mls-cluster-init is not active after a restart'
  echo 'kubernetes-node-smoke runtime: ok'
}

# What the learner does on the control plane: swap the staged binaries in and
# upgrade the cluster. This node's name is its hostname.
upgrade_control_plane() {
  export KUBECONFIG=/root/.kube/config
  staged=/opt/upgrade/$K8S_UPGRADE_VERSION
  install -m 0755 "$staged/kubeadm" "$staged/kubelet" "$staged/kubectl" /usr/bin/
  # SystemVerification: kubeadm cannot read the host's kernel configuration from a Pod
  # (the same preflight check mls-cluster-init ignores), so the learner passes it too.
  kubeadm upgrade apply "$K8S_UPGRADE_VERSION" --yes --ignore-preflight-errors=SystemVerification
  systemctl daemon-reload
  systemctl restart kubelet
  for _ in $(seq 60); do
    [[ $(kubectl get node "$(hostname)" -o jsonpath='{.status.nodeInfo.kubeletVersion}') == "$K8S_UPGRADE_VERSION" ]] && break
    sleep 5
  done
  mls-wait-cluster 300
  [[ $(kubectl version -o json | jq -r .serverVersion.gitVersion) == "$K8S_UPGRADE_VERSION" ]] || fail 'The API server was not upgraded'
}

# What the learner does on a joined node, after the control plane: the staged
# kubeadm and kubelet, `kubeadm upgrade node`, a kubelet restart.
upgrade_node() {
  staged=/opt/upgrade/$K8S_UPGRADE_VERSION
  install -m 0755 "$staged/kubeadm" "$staged/kubelet" "$staged/kubectl" /usr/bin/
  kubeadm upgrade node --ignore-preflight-errors=SystemVerification
  systemctl daemon-reload
  systemctl restart kubelet
  for _ in $(seq 60); do
    [[ $(kubelet --version) == "Kubernetes $K8S_UPGRADE_VERSION" ]] && systemctl is-active --quiet kubelet && return 0
    sleep 2
  done
  fail 'The kubelet is not running the upgrade version'
}

upgrade() {
  runtime
  upgrade_control_plane
  echo 'kubernetes-node-smoke upgrade: ok'
}

# On the control plane: <n> nodes, all Ready, all running <version> (the cluster's
# version unless given).
nodes() {
  local want=${1:?usage: kubernetes-node-smoke nodes <n> [version]} version=${2:-$K8S_VERSION}
  export KUBECONFIG=/root/.kube/config
  local ready=0
  for _ in $(seq 90); do
    ready=$(kubectl get nodes -o json | jq --arg v "$version" '[.items[] | select(.status.nodeInfo.kubeletVersion == $v and any(.status.conditions[]; .type == "Ready" and .status == "True"))] | length')
    [[ $ready == "$want" && $(kubectl get nodes -o name | wc -l) == "$want" ]] && break
    sleep 2
  done
  [[ $ready == "$want" ]] || fail "$ready of $want nodes are Ready at $version"
  echo "kubernetes-node-smoke nodes: $want Ready at $version"
}

# kube-bench runs on the node it is given, with the pinned benchmark definitions.
# Whether the cluster passes the CIS benchmark is not what this checks (a default
# kubeadm cluster does not pass all of it): that the tool runs here and reports
# results is. The totals go to stdout as JSON.
bench() {
  local targets=node
  [[ -e /etc/kubernetes/manifests/kube-apiserver.yaml ]] && targets=master,etcd,controlplane,policies,node
  # The Kubernetes version comes from the kubelet, which every node has (a worker has no kubeconfig for kube-bench to ask).
  version=$(kubelet --version | sed -E 's/^Kubernetes v([0-9]+\.[0-9]+).*/\1/')
  export KUBECONFIG=/root/.kube/config
  kube-bench run --version "$version" --targets "$targets" --config-dir /etc/kube-bench/cfg --config /etc/kube-bench/cfg/config.yaml --json > "$scratch/bench.json" 2> "$scratch/bench.err" \
    || { cat "$scratch/bench.err" >&2; fail 'kube-bench did not run'; }
  jq -e '.Totals and (.Controls | length > 0)' "$scratch/bench.json" > /dev/null || fail 'kube-bench wrote no results'
  jq -c --arg targets "$targets" '{targets: $targets, totals: .Totals}' "$scratch/bench.json"
  echo 'kubernetes-node-smoke kube-bench: ok'
}

case "${1:-}" in
  contents) contents ;;
  runtime) runtime ;;
  upgrade) upgrade ;;
  upgrade-control-plane) upgrade_control_plane ;;
  upgrade-node) upgrade_node ;;
  nodes) shift; nodes "$@" ;;
  kube-bench) bench ;;
  *) echo 'usage: kubernetes-node-smoke contents|runtime|upgrade|nodes|upgrade-control-plane|upgrade-node|kube-bench' >&2; exit 2 ;;
esac
