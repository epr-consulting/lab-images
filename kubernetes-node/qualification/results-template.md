# Qualification results: lab-kubernetes-node

Copy this file next to the run, fill it from `kubernetes-node-qualify run` (its
JSON lines and Markdown table) and attach it to epr-consulting/lab-images#53. A
cell holds `PASS`, `FAIL` or `SKIP` with the detail the script printed, and the
date. **`not run` means nobody has run it on that target; it is not a result.**
Never copy a result from another target or another image digest.

## Run

| | Kata guest kernel | AWS Intel pool |
| --- | --- | --- |
| Date and who ran it | not run | not run |
| Image (by digest) | not run | not run |
| Pod network (`/etc/mls/cni`) | not run | not run |
| Guest kernel (`uname -r`) and architecture | not run | not run |
| Runtime (Sysbox version, Kata version, instance type) | not run | not run |
| Command | `kubernetes-node-qualify run` (cni=flannel), then again with `/etc/mls/cni`=`cilium` | same |

## Results

| Check | Proves | Kata guest kernel | AWS Intel pool |
| --- | --- | --- | --- |
| provenance | kernel, architecture, user namespace, tool and Kubernetes versions of this node | not run | not run |
| offline-inputs | nothing was pulled from a registry at boot: every image came from the baked tarballs | not run | not run |
| apparmor-kernel | AppArmor is enabled in the guest kernel and a profile can be loaded with apparmor_parser | not run | not run |
| apparmor-pod | a Pod with an AppArmor Localhost profile starts and the profile is attached (needs containerd to allow AppArmor) | not run | not run |
| seccomp-kernel | the kernel applies a seccomp filter to a process (systemd SystemCallFilter blocks a syscall) | not run | not run |
| seccomp-pod | kubelet and containerd apply a Localhost seccomp profile to a Pod (an unknown profile is refused) | not run | not run |
| falco | Falco with the modern eBPF probe loads on this kernel and its rule fires on an event | not run | not run |
| gvisor | a Pod with the runsc RuntimeClass starts and runs under gVisor | not run | not run |
| cilium-agent | the Cilium agent and operator are Ready and the node is Ready on Cilium (cni=cilium) | not run | not run |
| cilium-policy | a NetworkPolicy makes Cilium enforce ingress on the selected Pod | not run | not run |

## Decisions that follow

Fill in only from the results above: which of the CKA/CKS tasks the target supports,
what stays closed (for instance `disable_apparmor = true` in the image's containerd
configuration if `apparmor-pod` fails), and which pod network is the default.
