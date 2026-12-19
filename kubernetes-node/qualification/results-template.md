# Qualification results: lab-kubernetes-node

Copy this file next to the run, fill it from `kubernetes-node-qualify run` (its
JSON lines and Markdown table) and attach it to epr-consulting/lab-images#53. A
cell holds `PASS`, `FAIL` or `SKIP` with the detail the script printed, and the
date. **`not run` means nobody has run it on that target; it is not a result.**
Never copy a result from another target or another image digest.

## Run

| | Kata guest kernel | AWS Intel pool | Dev Sysbox pool (Hetzner CPX42) |
| --- | --- | --- | --- |
| Date and who ran it | not run | not run | 19 Dec 2026, by Claude for Anis, from the Dev lab cluster |
| Image (by digest) | not run | not run | `ghcr.io/epr-consulting/lab-kubernetes-node@sha256:d762f120b6dcfdffb8af13dab03e616a97cf318a0f87113c10ba544f70ba0e48` (the combined #54+#55+#56 test build of CI run 50528794129, not a release) |
| Pod network (`/etc/mls/cni`) | not run | not run | flannel for every check but the two cilium ones, which ran in a second Pod with cilium |
| Guest kernel (`uname -r`) and architecture | not run | not run | 6.8.0-155-generic, x86_64 (Sysbox shares the host kernel), cgroup2, BTF present, user namespace `0 → 6619136 (65536)` |
| Runtime (Sysbox version, Kata version, instance type) | not run | not run | Sysbox pool of Dev (Sysbox CE 0.7.2 per docs/sysbox-lab-pool-dev.md; not read from the node), Hetzner CPX42, node `sysbox-g8-m0` |
| Command | `kubernetes-node-qualify run` (cni=flannel), then again with `/etc/mls/cni`=`cilium` | same | `kubernetes-node-qualify run` in a Sysbox Pod; `run cilium-agent cilium-policy provenance` in a cilium Pod |

## Results

| Check | Proves | Kata guest kernel | AWS Intel pool | Dev Sysbox pool (19 Dec 2026) |
| --- | --- | --- | --- | --- |
| provenance | kernel, architecture, user namespace, tool and Kubernetes versions of this node | not run | not run | PASS: kernel 6.8.0-155-generic, x86_64, BTF present, cgroup2fs |
| offline-inputs | nothing was pulled from a registry at boot: every image came from the baked tarballs | not run | not run | PASS: no PullImage in containerd's journal; 16 images present |
| apparmor-kernel | AppArmor is enabled in the guest kernel and a profile can be loaded with apparmor_parser | not run | not run | FAIL: AppArmor is enabled but a profile cannot be loaded in the Pod: `Cache read/write disabled: interface file missing` (no AppArmor securityfs inside the Pod) |
| apparmor-pod | a Pod with an AppArmor Localhost profile starts and the profile is attached (needs containerd to allow AppArmor) | not run | not run | SKIP: containerd has `disable_apparmor = true` (and the profile cannot load anyway, see apparmor-kernel) |
| seccomp-kernel | the kernel applies a seccomp filter to a process (systemd SystemCallFilter blocks a syscall) | not run | not run | PASS: a systemd `SystemCallFilter` makes a filtered `uname` fail |
| seccomp-pod | kubelet and containerd apply a Localhost seccomp profile to a Pod (an unknown profile is refused) | not run | not run | PASS: a Pod with an existing Localhost profile runs, one with a missing profile is refused |
| falco | Falco with the modern eBPF probe loads on this kernel and its rule fires on an event | not run | not run | PASS: the modern eBPF probe loaded and the rule fired |
| gvisor | a Pod with the runsc RuntimeClass starts and runs under gVisor | not run | not run | FAIL: `FailedCreatePodSandBox ... OCI runtime create failed: creating container: configuring device cgroup: loading device filter: operation not permitted` (runsc cannot load its device-cgroup eBPF filter in the user namespace) |
| cilium-agent | the Cilium agent and operator are Ready and the node is Ready on Cilium (cni=cilium) | not run | not run | FAIL: the agent's init containers fail: `mount-bpf-fs`: `/sys/fs/bpf` is not a shared mount, and after making `/sys` shared, `mount: /sys/fs/bpf: permission denied` (bpffs cannot be mounted in the user namespace); the node stays NotReady |
| cilium-policy | a NetworkPolicy makes Cilium enforce ingress on the selected Pod | not run | not run | FAIL: the test Pod does not start (no pod network) |

## Decisions that follow

From the Dev Sysbox column (the Kata and AWS columns are still not run, so nothing is decided for them): flannel stays the default pod network, because Cilium cannot start in a Sysbox Pod on this kernel; gVisor (`runsc`) and AppArmor are not usable in a Sysbox Pod either, so CKS tasks that need them need the Kata target (or another runtime) and cannot be offered on Sysbox; seccomp profiles and Falco's modern eBPF probe do work. These are results of one Sysbox node on one kernel; do not extend them to Kata or AWS.

Fill in only from the results above: which of the CKA/CKS tasks the target supports,
what stays closed (for instance `disable_apparmor = true` in the image's containerd
configuration if `apparmor-pod` fails), and which pod network is the default.
