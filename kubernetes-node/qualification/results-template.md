# Qualification results: lab-kubernetes-node

Copy this file next to the run, fill it from `kubernetes-node-qualify run` (its
JSON lines and Markdown table) and attach it to epr-consulting/lab-images#53. A
cell holds `PASS`, `FAIL` or `SKIP` with the detail the script printed, and the
date. **`not run` means nobody has run it on that target; it is not a result.**
Never copy a result from another target or another image digest.

## Run

| | Kata guest kernel | AWS Intel pool | Dev Sysbox pool (Hetzner CPX42) |
| --- | --- | --- | --- |
| Date and who ran it | 20 Dec 2026, by Claude for Anis, on a disposable AWS instance (terminated afterwards) | 20 Dec 2026, by Claude for Anis, on the same disposable AWS instance (terminated afterwards) | 19 Dec 2026, by Claude for Anis, from the Dev lab cluster |
| Image (by digest) | `ghcr.io/epr-consulting/lab-kubernetes-node@sha256:3bc1493ae081c075c629c35388a872f1a4118e4b6c8151755b487cf66e4cf412` (published main, commit 93971345) | same digest | `ghcr.io/epr-consulting/lab-kubernetes-node@sha256:d762f120b6dcfdffb8af13dab03e616a97cf318a0f87113c10ba544f70ba0e48` (the combined #54+#55+#56 test build of CI run 50528794129, not a release) |
| Pod network (`/etc/mls/cni`) | flannel for every check but the two cilium ones, which ran in a second Pod with cilium | same | flannel for every check but the two cilium ones, which ran in a second Pod with cilium |
| Guest kernel (`uname -r`) and architecture | `6.18.56-mls-kata` (the pinned guest kernel, release asset sha256 `5a4310ee…19f3a`), x86_64, cgroup2, BTF present; AppArmor enabled (`/sys/module/apparmor/parameters/enabled` = Y) | `7.0.0-1021-aws` (Ubuntu 24.04.5, Sysbox shares the host kernel), x86_64, cgroup2, BTF present, user namespace `0 → 1689845760 (65536)` | 6.8.0-155-generic, x86_64 (Sysbox shares the host kernel), cgroup2, BTF present, user namespace `0 → 6619136 (65536)` |
| Runtime (Sysbox version, Kata version, instance type) | Kata 4.3.1 (kata-deploy chart `sha256:8eab352a…61d2e`, archive checksum as in `infra/pins/runtime.json`), `kata-qemu-runtime-rs`, QEMU 11.0.1, nested KVM on one AWS c7i.2xlarge (8 vCPU, 16 GiB, Xeon Platinum 8488C, us-east-1), k3s v1.35.6+k3s1; VM 4 vCPU and 8 GiB, a privileged Pod inside the VM ([`kata-pod.yaml`](kata-pod.yaml)) | Sysbox CE 0.7.2 (`sysbox-runc` RuntimeClass, k3s containerd drop-in) on the same c7i.2xlarge; Pod with `hostUsers: false`, no privileges | Sysbox pool of Dev (Sysbox CE 0.7.2 per docs/sysbox-lab-pool-dev.md; not read from the node), Hetzner CPX42, node `sysbox-g8-m0` |
| Command | `kubernetes-node-qualify run` (cni=flannel), then again with `/etc/mls/cni`=`cilium` | same | `kubernetes-node-qualify run` in a Sysbox Pod; `run cilium-agent cilium-policy provenance` in a cilium Pod |

Each column has the status **as shipped** (the image and a Pod that follows the README). Where a
Kata result only changed after a step the image does not do yet, the cell says `FAIL`/`SKIP` as shipped and
what the same check did after the step.

## Results

| Check | Proves | Kata guest kernel (20 Dec 2026) | AWS Intel pool (20 Dec 2026) | Dev Sysbox pool (19 Dec 2026) |
| --- | --- | --- | --- | --- |
| provenance | kernel, architecture, user namespace, tool and Kubernetes versions of this node | PASS: kernel 6.18.56-mls-kata, x86_64, BTF present, cgroup2fs, UID map `0 0 4294967295` (root of the guest) | PASS: kernel 7.0.0-1021-aws, x86_64, BTF present, cgroup2fs | PASS: kernel 6.8.0-155-generic, x86_64, BTF present, cgroup2fs |
| offline-inputs | nothing was pulled from a registry at boot: every image came from the baked tarballs | PASS (flannel): no PullImage in containerd's journal; 16 images present. In the cilium Pod the check says FAIL: kubelet asks containerd to `PullImage` the two digest-pinned Cilium images (4 log lines), which returned at once from the 16 baked images; the check counts the log line, not a fetched layer, so this needs a lab network that denies the registry to settle | PASS (flannel): no PullImage in containerd's journal; 16 images present. The cilium Pod has the same two `PullImage` lines (the check says FAIL, same reading as Kata) | PASS: no PullImage in containerd's journal; 16 images present |
| apparmor-kernel | AppArmor is enabled in the guest kernel and a profile can be loaded with apparmor_parser | FAIL as shipped: AppArmor is enabled, but `/sys/kernel/security` is empty in the Pod (`interface file missing`, securityfs is not mounted). PASS after `mount -t securityfs securityfs /sys/kernel/security`: a profile loads and is listed | FAIL: AppArmor is enabled but a profile cannot be loaded in the Pod: `Cache read/write disabled: interface file missing` (no AppArmor securityfs inside the Pod) | FAIL: AppArmor is enabled but a profile cannot be loaded in the Pod: `Cache read/write disabled: interface file missing` (no AppArmor securityfs inside the Pod) |
| apparmor-pod | a Pod with an AppArmor Localhost profile starts and the profile is attached (needs containerd to allow AppArmor) | SKIP as shipped: containerd has `disable_apparmor = true`. With `disable_apparmor = false` and securityfs mounted: FAIL (`Cannot enforce AppArmor: AppArmor is not enabled on the host`, the kubelet decides once at start) and PASS after a kubelet restart: the Pod runs with the Localhost profile | SKIP: containerd has `disable_apparmor = true` (and the profile cannot load anyway, see apparmor-kernel) | SKIP: containerd has `disable_apparmor = true` (and the profile cannot load anyway, see apparmor-kernel) |
| seccomp-kernel | the kernel applies a seccomp filter to a process (systemd SystemCallFilter blocks a syscall) | PASS: a systemd `SystemCallFilter` makes a filtered `uname` fail | PASS: a systemd `SystemCallFilter` makes a filtered `uname` fail | PASS: a systemd `SystemCallFilter` makes a filtered `uname` fail |
| seccomp-pod | kubelet and containerd apply a Localhost seccomp profile to a Pod (an unknown profile is refused) | PASS: a Pod with an existing Localhost profile runs, one with a missing profile is refused | PASS: a Pod with an existing Localhost profile runs, one with a missing profile is refused | PASS: a Pod with an existing Localhost profile runs, one with a missing profile is refused |
| falco | Falco with the modern eBPF probe loads on this kernel and its rule fires on an event | PASS: the modern eBPF probe loaded and the rule fired | PASS: the modern eBPF probe loaded and the rule fired | PASS: the modern eBPF probe loaded and the rule fired |
| gvisor | a Pod with the runsc RuntimeClass starts and runs under gVisor | PASS: the Pod runs with runtime handler runsc (a runsc process exists), with flannel and with cilium | FAIL: `FailedCreatePodSandBox ... OCI runtime create failed: creating container: configuring device cgroup: loading device filter: operation not permitted` (same as Dev) | FAIL: `FailedCreatePodSandBox ... OCI runtime create failed: creating container: configuring device cgroup: loading device filter: operation not permitted` (runsc cannot load its device-cgroup eBPF filter in the user namespace) |
| cilium-agent | the Cilium agent and operator are Ready and the node is Ready on Cilium (cni=cilium) | FAIL as shipped: the agent's `mount-bpf-fs` init container is refused by containerd, `path "/sys/fs/bpf" is mounted on "/sys" but it is not a shared mount`; the node stays NotReady. PASS after `mount --make-rshared /` in the VM: the node turned Ready, the agent and operator are Ready and `cilium-dbg status --brief` is OK | FAIL: the same `/sys/fs/bpf ... not a shared mount` refusal of `mount-bpf-fs`, the node stays NotReady (the second step Dev reached, `mount: /sys/fs/bpf: permission denied` in the user namespace, was not repeated here) | FAIL: the agent's init containers fail: `mount-bpf-fs`: `/sys/fs/bpf` is not a shared mount, and after making `/sys` shared, `mount: /sys/fs/bpf: permission denied` (bpffs cannot be mounted in the user namespace); the node stays NotReady |
| cilium-policy | a NetworkPolicy makes Cilium enforce ingress on the selected Pod | FAIL as shipped: the test Pod does not start (no pod network). PASS after `mount --make-rshared /`: Cilium enforces ingress policy on the Pod (`policy-enabled: ingress`); connectivity is not exercised | FAIL: the test Pod does not start (no pod network) | FAIL: the test Pod does not start (no pod network) |

In the cilium Pods of the Sysbox and as-shipped Kata runs, `seccomp-pod`, `gvisor` and the
other Pod-starting checks also say FAIL; that is the missing pod network, not the feature (the
flannel run is the result of those checks). On Kata after the `mount --make-rshared /` step,
`seccomp-pod`, `gvisor`, `cilium-agent` and `cilium-policy` were run again in the same Pod and all passed.

## Decisions that follow

**Sysbox (Dev and AWS Intel agree):** flannel stays the default pod network, because Cilium cannot start
in a Sysbox Pod; gVisor (`runsc`) and AppArmor are not usable in a Sysbox Pod either, so the CKS tasks that
need them cannot be offered on Sysbox; seccomp profiles and Falco's modern eBPF probe do work. The two
Sysbox pools differ in the host kernel (6.8 on Dev, 7.0 on the AWS node) and gave the same result on every check.

**Kata (kata-qemu-runtime-rs 4.3.1, guest kernel 6.18.56-mls-kata, nested KVM on AWS c7i.2xlarge):** every
check passes, so the CKS tasks that Sysbox cannot host (gVisor, AppArmor, Cilium and NetworkPolicy
enforcement) belong on the Kata target, with seccomp and Falco. Three things are not done by the image or by
the Pod as it is today, and a Kata lab has to do them before the learner starts (all inside the VM,
before the CKS tasks need them):

1. `mount --make-rshared /`, or Cilium's `mount-bpf-fs` init container is refused.
2. `mount -t securityfs securityfs /sys/kernel/security`, or no AppArmor profile can load.
3. For AppArmor Pods: `disable_apparmor = false` in `/etc/containerd/config.toml`, and the kubelet started
   (or restarted) after step 2, because it decides whether AppArmor is enabled once, at start.

Also what the Kata Pod needs, as in [`kata-pod.yaml`](kata-pod.yaml): a privileged container (inside the VM only),
memory-backed `emptyDir` volumes for `/var/lib/containerd`, `/var/lib/kubelet`, `/var/lib/mls` and `/var/lib/etcd`
(overlayfs refuses the VM's virtio-fs root), `/sys/fs/cgroup/init` and `/dev/kmsg` created before systemd starts,
and 4 vCPU and 8 GiB. The node was Ready about 35 s after the container started with the image present (flannel).

These are results of one Kata node on one guest kernel and one Sysbox node per host kernel; do not extend
them to another kernel or image digest.

Fill in only from the results above: which of the CKA/CKS tasks the target supports,
what stays closed (for instance `disable_apparmor = true` in the image's containerd
configuration if `apparmor-pod` fails), and which pod network is the default.
