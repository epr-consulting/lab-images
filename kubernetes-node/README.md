# lab-kubernetes-node

The machine of a Kubernetes practice lab (CKA and CKS style): one Pod per
session that runs a complete single-node cluster of its own, which the learner
administers as root. Like [lab-linux](../linux/README.md), the image is the
environment itself. Tools only: no lab content, question, solution or grading
logic goes into it; the platform delivers those at run time.

The image runs only as an **unprivileged Pod under the Sysbox runtime**
(`runtime_class sysbox-runc`, `hostUsers: false`). Root in the Pod is not root on
the host, the kernel is the host's, and the Pod has no AppArmor and loads no
kernel modules. Never start it as a privileged runc container on a shared host or CI
runner. It needs no volume, no port and no service account token
(`automountServiceAccountToken: false`), and the image carries none.

## Contents

Pinned in [`versions.env`](versions.env), [`pins.sha256`](pins.sha256) and
[`images.lock`](images.lock). Each Kubernetes and etcd pin is a release at least
14 days old.

| What | Version | Where |
| --- | --- | --- |
| Base | Ubuntu 24.04.5 LTS (the digest of lab-linux), systemd 255 as PID 1 | `ENTRYPOINT ["/sbin/init"]` |
| containerd, runc | containerd.io 2.3.6 (the docker tier's), overlayfs snapshotter, `SystemdCgroup = true` | `/etc/containerd/config.toml` |
| kubeadm, kubelet, kubectl | v1.35.11 (the cluster's version) | `/usr/bin` |
| etcdctl, etcdutl | v3.6.6, the etcd that kubeadm v1.35.11 deploys (`registry.k8s.io/etcd:3.6.6-0`) | `/usr/local/bin` |
| crictl | v1.35.0 (the lab-linux observer's), configured for containerd | `/usr/local/bin`, `/etc/crictl.yaml` |
| CNI plugins | v1.10.0 | `/opt/cni/bin` |
| Pod network | flannel v0.28.11, bundled manifest with the `host-gw` backend, pod CIDR `10.244.0.0/16` | `/opt/cni/manifests/kube-flannel.yml` |
| Tools | jq, vim, curl, openssl, iptables, conntrack, socat, ip, ping, nc; kubectl completion and the `k` alias | |
| CKS tools | kube-bench v0.17.0 (benchmarks in `/etc/kube-bench/cfg`), Trivy v0.77.0, Falco 0.45.2 with falcoctl, `/etc/falco` rules and the container plugin, gVisor release 20261130.0 (`runsc`, the containerd shim and its helpers), `apparmor_parser` and `aa-status` | `/usr/local/bin`, `/etc/kube-bench`, `/etc/falco`, `/usr/share/falco` |
| Enforcing pod network | Cilium v1.20.5 (chart rendered at build time by Helm v3.22.1, which is not shipped): one operator, kube-proxy kept, no Hubble, no Envoy; the images are baked, the manifest is `/opt/cni/manifests/cilium.yaml` | `/opt/images/cilium`, `/opt/cni/manifests/cilium.yaml` |
| Upgrade target | v1.36.7 kubeadm, kubelet, kubectl, with etcdctl and etcdutl v3.6.8 | `/opt/upgrade/v1.36.7/` (staged, not installed) |

Every downloaded file is checked against `pins.sha256` and every container image is
copied by the digest of its multi-architecture index in `images.lock`, by
[`download.sh`](download.sh), natively on AMD64 and ARM64. A moved upstream file or
tag fails the build.

### The images are baked in

The lab network denies everything, so a Pod has no registry and no DNS. The image
holds the images of both versions as tarballs, one `docker-archive` per image, in
`/opt/images/`:

- `current/`: what `kubeadm config images list` names for v1.35.11 (kube-apiserver,
  kube-controller-manager, kube-scheduler, kube-proxy, coredns, pause, etcd);
- `upgrade/`: the same list for v1.36.7;
- `cni/`: flannel and its CNI plugin.

`mls-cluster-init` imports them into containerd's `k8s.io` namespace at first boot
(rather than baking containerd's own store, which Sysbox's volume for
`/var/lib/containerd` hides). The smoke test checks that the tarballs are exactly
kubeadm's lists, so a version bump that forgets an image fails CI.

### Size

About 3.4 GB uncompressed: the image tarballs are 1.8 GB (of which Cilium's 0.82 GB), the CKS tools
0.5 GB, the staged upgrade 0.22 GB and the CNI plugins and manifest 0.13 GB. The first boot unpacks the images
into containerd, which takes another 1.8 GB of ephemeral storage in
`/var/lib/containerd`; a session needs that headroom. Importing took 20 seconds on a
plain Docker host (a measurement outside Sysbox, which has not been repeated under it).

## The readiness contract

| | |
| --- | --- |
| First-boot service | `mls-cluster-init.service`, a `Type=oneshot` with `RemainAfterExit`, enabled; it is **active once the node is Ready** |
| Wait script | `/usr/local/bin/mls-wait-cluster [seconds]`: blocks until every node is Ready (default 300 s, or `$MLS_WAIT_TIMEOUT`); exit 0 ready, 1 timed out, 2 bad usage |
| Kubeconfig | `/root/.kube/config` (mode 0600; a copy of `/etc/kubernetes/admin.conf`); written by the service, absent before it |
| Upgrade staging | `/opt/upgrade/v1.36.7/{kubeadm,kubelet,kubectl,etcdctl,etcdutl}` |
| Cluster | one control-plane node, with the control-plane taint removed so that workloads run; Kubernetes v1.35.11; pods `10.244.0.0/16`, services `10.96.0.0/12`; state in `/var/lib/mls` |

A lab's setup script runs `mls-wait-cluster` (or
`systemctl is-active mls-cluster-init`) before it uses the cluster.

`mls-cluster-init` is idempotent. A finished initialisation exits at once on
later boots and restarts of the unit; a failed one resumes (an interrupted
`kubeadm init` is reset and repeated), and systemd repeats a failed unit up to four
times an hour. Initialisation needs no network. The kubeadm configuration it
writes (`/var/lib/mls/kubeadm-init.yaml`) enables `KubeletInUserNamespace`, turns
the kubelet's swap check off, leaves kube-proxy's conntrack settings alone and
ignores the preflight checks of a real machine that the Pod cannot satisfy (swap,
system verification, `br_netfilter`).

### What the learner upgrades

The image installs v1.35.11 and stages v1.36.7. A lab that practices the upgrade
has the learner follow the kubeadm procedure: copy the binaries from
`/opt/upgrade/v1.36.7/` over `/usr/bin`, `kubeadm upgrade plan` and
`kubeadm upgrade apply v1.36.7`, restart the kubelet. Its images are already in
containerd. The staged directory is not on the `PATH` and not a lab.

## More than one node

The same image is a worker. A Pod's builder writes `worker` to `/etc/mls/role`
(default `control-plane`) before first boot, like `/etc/mls/cni`; `mls-cluster-init`
then only imports the images and exits, so the unit is active and the worker waits.
On the control plane, `mls-join-info` prints `<host:port> <token> <ca-cert-hash>` (a
fresh token, valid for one hour); on each worker, `mls-join-worker <host:port> <token>
<hash>` runs `kubeadm join` (the same ignored preflight checks as the init; the
kubelet settings come from the cluster's own kubelet configuration) and is idempotent
like the init. The workers need the control plane's API server (port 6443) on the Pod
network and no registry.

`tests/three-node-smoke.sh` is the harness: it starts one control plane and two workers
as Sysbox Pods in a namespace of its own, joins them, runs a workload and kube-bench on
every node, upgrades the control plane and then the workers, and writes a Markdown
result with the times (time to three Ready nodes against the 120 s target of
epr-consulting/workspace#71). It needs a cluster with the `sysbox-runc` RuntimeClass
and a pinned image digest:

```sh
IMAGE=ghcr.io/epr-consulting/lab-kubernetes-node@sha256:<digest> CNI=flannel tests/three-node-smoke.sh result.md
```

It ran on Dev's Sysbox pool on 19 December 2026 (see below). CI cannot provide Sysbox and
only checks that the script parses; the result file it writes is what shows a run, with
the date, the image and the cluster. The Pods tolerate the pool's
`mylabskills.io/dedicated=lab` taint.

**Dev run, flannel, 19 Dec 2026** (Hetzner CPX42, kernel 6.8.0-155, image already on the
node): boot, join, a workload spread over three nodes, kube-bench on every node and the
upgrade of all three to v1.36.7 passed; three Ready nodes 53 s after applying the Pods.
Two things a learner needs: `kubeadm upgrade apply` and `kubeadm upgrade node` need
`--ignore-preflight-errors=SystemVerification` in this Pod (kubeadm cannot read the host
kernel configuration, the check `mls-cluster-init` ignores too), and kube-bench is given
the Kubernetes version from the kubelet because a worker has no kubeconfig to ask.

**Dev run of the published main image, flannel, 19 Dec 2026** (image
`sha256:3bc1493ae081c075c629c35388a872f1a4118e4b6c8151755b487cf66e4cf412`, commit 93971345,
pulled cold from ghcr onto a freshly created Sysbox node, scripts exactly as shipped): all
five phases passed; three Ready nodes 92 s after applying the Pods (target 120 s), the boot
phase 79 s including the pull.

## The pod network and NetworkPolicy

flannel connects the pods and masquerades their traffic, but it does not implement
`NetworkPolicy`: a policy is accepted and then ignored. The image therefore carries a
second pod network, **Cilium**, which enforces it. Which one a Pod starts with is
decided by whoever builds the Pod, before first boot, by the file `/etc/mls/cni`
(`flannel`, the default when the file is missing or empty, or `cilium`);
`mls-cluster-init` imports only the images of the chosen network, so the first boot
does not load the 0.8 GB of the other. A different value fails the unit.

Cilium here is the chart's default datapath with `kubeProxyReplacement=false` and
Kubernetes IPAM (the pod CIDR kubeadm hands each node), so kube-proxy stays. Whether
Cilium's agent runs, and enforces a policy, inside an unprivileged Sysbox Pod was tried on
Dev's Sysbox pool on 19 December 2026 (kernel 6.8.0-155): **it does not start**. Its
`mount-bpf-fs` init container cannot mount bpffs in the Pod's user namespace (`mount:
/sys/fs/bpf: permission denied`) and the node stays NotReady; the same happened on an AWS Intel Sysbox node
(kernel 7.0, 20 December 2026). So Cilium is baked in and selectable, but cannot be used on Sysbox as it is;
flannel stays the default. On a Kata VM (guest kernel 6.18.56-mls-kata) the agent starts and enforces a
NetworkPolicy once the VM's root mount is made shared (`mount --make-rshared /`), see
[`qualification/`](qualification/results-template.md) (epr-consulting/lab-images#53).

## The CKS tools

All of them are checksummed downloads of upstream releases (see Moving the versions),
natively on both architectures, and none carries content:

- **kube-bench** with the upstream benchmark definitions. It reads them from
  `/etc/kube-bench/cfg`, which is kube-bench's default `--config-dir`, so `kube-bench run` finds them.
- **Trivy** scans images, file systems and configuration and writes SBOMs (checked in the
  contents test, offline). Its vulnerability database is not in the image: it changes daily
  and cannot be pinned, and the lab network has none to download it from, so
  vulnerability scans need a database that the lab provides.
- **Falco** with the default rules and the container plugin. No kernel driver is built or
  installed; Falco's modern eBPF probe is part of the binary, and whether the guest kernel
  can load it is qualified in epr-consulting/lab-images#53.
- **gVisor**: `runsc`, `containerd-shim-runsc-v1` and their helpers. containerd has the
  `runsc` runtime registered; the learner creates the `RuntimeClass`. On Dev's Sysbox pool a `runsc` Pod
  does not start (`loading device filter: operation not permitted`: runsc cannot load its device-cgroup eBPF
  filter in the user namespace), so it needs another runtime.
- **AppArmor tooling** (`apparmor_parser`, `aa-status`). The kernel decides whether a
  profile can be loaded; containerd's `disable_apparmor = true` stays, as in the Pod there
  is none. On Dev's Sysbox pool a profile cannot even be loaded in the Pod (no AppArmor interface), so
  AppArmor tasks need another runtime. Falco's modern eBPF probe did load there and fire a rule, and seccomp
  profiles work (the recorded results are in `qualification/` of the qualification PR, #56).

## Qualification of the guest kernel and runtime

Tools installed are not features working. `kubernetes-node-qualify` (in the image) asks
the node it runs on, and records one `PASS`, `FAIL` or `SKIP` with its evidence per
check: `provenance` (kernel, architecture, user namespace, versions), `offline-inputs`
(no registry pull at boot), `apparmor-kernel` and `apparmor-pod`, `seccomp-kernel` and
`seccomp-pod`, `falco` (modern eBPF probe loads and a rule fires), `gvisor` (a Pod with a
`runsc` RuntimeClass runs), and, on a Pod started with `/etc/mls/cni` = `cilium`,
`cilium-agent` and `cilium-policy` (Cilium enforces a NetworkPolicy on a Pod's
endpoint). Run it in a Sysbox Pod after `mls-wait-cluster`:

```sh
kubernetes-node-qualify list
kubernetes-node-qualify run            # all checks; JSON lines on stdout, a Markdown table in /tmp/qualification.md
kubernetes-node-qualify run falco gvisor
```

[`qualification/results-template.md`](qualification/results-template.md) is where the
targets are recorded: the Kata guest kernel and the AWS Intel Sysbox pool (both run on
20 December 2026 on a disposable c7i.2xlarge), and Dev's Sysbox pool. In short: Sysbox runs
seccomp and Falco only; Kata, with three boot steps listed there, passes every check, including
gVisor, AppArmor and Cilium. **A cell that says `not run` means nobody has run it on that target.**
[`qualification/kata-pod.yaml`](qualification/kata-pod.yaml) is the Pod the Kata column ran in. A check that cannot apply
says `SKIP` with the reason, for example `apparmor-pod` while the image's containerd has
`disable_apparmor = true`. Connectivity under Cilium is not exercised, because the
image bakes no image with a shell or a network tool (a lab provides its own).

## Tests

CI builds and checks the image on native AMD64 and ARM64. Pull requests build
only; pushes to `main` publish `ghcr.io/epr-consulting/lab-kubernetes-node:<full-commit-sha>`.
Deployments pin the published manifest digest.

```sh
docker buildx build --build-context shell=control --load -t kubernetes-node-test kubernetes-node
docker run --rm --network none --cap-drop ALL --entrypoint /usr/local/bin/kubernetes-node-smoke kubernetes-node-test contents
```

`kubernetes-node-smoke contents` needs no privilege and no network. It checks the
base, the versions of every binary, the staged upgrade, the etcd version against what
kubeadm deploys, the baked images against `kubeadm config images list` of both
versions, the containerd settings with `containerd config dump`, the unit files with
`systemd-analyze verify`, that nothing carries cluster state or a token, and
`mls-wait-cluster` against a stub `kubectl` (Ready, not Ready, no nodes, no
kubeconfig, bad argument), and `mls-join-worker` and `mls-join-info` against bad arguments and a node that
has no cluster or is not a worker.

`kubernetes-node-smoke runtime` and `kubernetes-node-smoke upgrade` check the
running node and the whole upgrade, and need a Sysbox Pod (`hostUsers: false`);
the second changes the cluster, so it needs a Pod you throw away. CI cannot run
Sysbox, so **neither has run in CI**: the first boot, the nested kubelet and
containerd in the user namespace, flannel and the upgrade are qualified on a Sysbox
node, not here.

## Moving the versions

Change `versions.env`, then `pins.sha256` (the checksums dl.k8s.io publishes beside
each Kubernetes binary, GitHub's for the others) and `images.lock` (the index
digests of `kubeadm config images list --kubernetes-version <version>`) together;
the smoke test fails if they disagree. The pause image of `versions.env` is the one
kubeadm lists for the cluster's version.
