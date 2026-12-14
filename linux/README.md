# lab-linux

The machine of a Linux basic lab (epr-consulting/lab-images#15): the backend's
`container` driver (epr-consulting/backend#467) starts one Kubernetes Pod per
session from this image, and the learner's web terminal execs `bash` in it.
[lab-control](../control/README.md) is the terminal pod of the other labs; this
image is the environment itself, so the learner works as root on it. The
Dockerfile has four tiers. An unqualified build still selects `basic`:

| Target | Tools |
| --- | --- |
| `basic` | bash 5.2 with bash-completion, vim 9.1 (full; `vi` is the same vim) and nano 7.2, less, man-db with the pages of these tools and `manpages`; coreutils, findutils, grep, sed, gawk, diffutils, file, jq; tar, gzip, xz, zip, unzip, rsync; ps, top and friends (procps), killall, fuser, pstree (psmisc), util-linux, e2fsprogs; useradd, usermod, groupadd, chpasswd, chage and passwd (passwd, login), adduser, sudo 1.9; getfacl, setfacl (acl), getfattr, setfattr (attr); cron 3.0, logrotate 3.21; ip, ss (iproute2), ping, dig, nslookup, host (bind9-dnsutils), curl, OpenSSH client; ca-certificates, locales (`C.UTF-8` is the default, `locale-gen` works), tzdata; tini |
| `systemd` | `basic` plus systemd as PID 1, systemctl and D-Bus; a machine ID generated at boot |
| `docker` | `systemd` plus pinned Docker CE/CLI 29.8.1, containerd 2.3.6 and the Buildx 0.39.1 and Compose 5.8.1 CLI plugins; Unix socket access only |
| `observer` | A static bounded file-reader on the pinned platform busybox image; runs outside the learner VM |

The `basic` tier is Ubuntu 24.04 with those packages and nothing else: no systemd, no build
toolchain, no sshd and no Docker. `dnsutils` is a transitional package, so the
image installs what it installs, `bind9-dnsutils`. About 260 MB uncompressed.
Most of that is vim's runtime and Python library (about 60 MB), ICU for `dig`
(36 MB), `locales` (17 MB) and the man pages (12 MB).

## VM tiers

`systemd` and `docker` are tools for backend #467's Kata VM driver. They
require a separately qualified Kata RuntimeClass. Building or publishing an
image does not enable a platform template or qualify an AWS node pool. Never
start these tiers as privileged runc containers on a shared host or CI runner.

`mylabskills-vm-init` creates the empty cgroup-v2 `init` leaf before starting
systemd, so Kata can attach exec sessions, and creates `/dev/kmsg` inside the
VM when absent. It fails if the VM lacks the necessary delegation. Each boot
generates its own machine ID. No service account token, host directories,
credentials or grading logic belong in the machine. The one exception is a
static BusyBox in `/usr/lib/mylabskills/tools` (with a link per applet), which
backend #468's live checks read `/proc`, `/sys` and systemd's files with. It
holds no grading logic, and a root learner could replace it: the product
accepts that risk for live state only, which no observer outside the VM can
see. Disk checks still use the independent observer.

Docker uses `vfs` on its writable root: nested overlayfs cannot use virtio-fs
as an upper directory. This avoids an unbooked memory-backed Docker store;
the worker must still enforce and qualify the machine's disk and RAM limits.
Docker exposes only its Unix socket. Mirror access and denial of host,
platform, other-session and internet traffic are enforced by the platform's
network boundary, not by a guest daemon configuration root could edit.

CI checks VM contents without privileges using `linux-vm-smoke contents`.
Real boot and service checks use `linux-vm-smoke runtime` inside a Kata Pod;
they must also exercise an offline nested container, exec, limits and teardown
before qualifying the platform environment. They do not use `linux-smoke`,
whose no-systemd and reduced-capability assertions belong to `basic`.

## Preparing VM boot caches

The Systemd and Docker targets build the dynamic linker and journal catalogs,
run systemd-sysusers, then use systemd-update-done to stamp `/etc/.updated` and
`/var/.updated`. This avoids repeating image-time update work over virtiofs on
every fresh VM. Normal tmpfiles setup and services still run, and each machine
ID is generated at runtime. A later `/usr` update can trigger the normal update
units again ([systemd update stamps](https://www.freedesktop.org/software/systemd/man/261/systemd-update-done.html)).

The contents smoke verifies both caches and current stamps. A local nested Kata
A/B at 1 CPU/1 GiB observed Docker readiness around 62 seconds before preparation
and 53 seconds after it; the prepared guest skipped the update units. This is
an improvement, not the platform's under-30-second native Intel qualification.
The runtime must wait for required services rather than equating Pod Running
with a ready Docker daemon.

## Independent file observer

VM root can cover a read-only tool mount. The `observer` tool is intended for
a separate trusted Pod outside that VM, with a read-only root, no service-account
token and no network. The platform binds only the fixed containerd CRI socket
at `/runtime.sock` and the actual Kata shim's `/proc/PID` directory at `/machine`,
both read-only. The container bundle is reached through
`/machine/root/run/k3s/containerd/io.containerd.runtime.v2.task/k8s.io/CID`.
This uses the shim's mount namespace: the same bundle path in the host's own
namespace can have an empty `rootfs`, and directly binding the foreign mount
can fail. The hostPath is restricted to that process directory, but its `root`
link exposes the shim's filesystem view; it is a privileged observation boundary.

The real process-directory observation requires `SYS_PTRACE`,
`DAC_READ_SEARCH` and an unconfined AppArmor profile on the observer outside the
learner VM. These are operator-owned settings, not learner capabilities.
Pod/image/Node placement and exec admission must permit only the exact owned
resources and typed observer commands. The worker must not gain a general
shell, generic `ROOT` mode or arbitrary host-path access through this Pod.
A read-only bind of
the CRI socket does **not** make its RPCs read-only: the immutable binary and
the exec/Pod boundary are critical. No general CRI forwarding is provided.

Its executable never comes from the learner's volume. It contains no expected
answers, hidden tests or grading rules; it returns bounded file data or metadata.

```
mls-file-observer ROOT read PATH MAX_BYTES
mls-file-observer ROOT stat PATH
mls-file-observer ROOT stat-follow PATH
mls-file-observer --inspect CID NAMESPACE POD UID
mls-file-observer --machine CID PID NAMESPACE POD UID read PATH MAX_BYTES
mls-file-observer --machine CID PID NAMESPACE POD UID stat-follow PATH
mls-file-observer --inventory NAMESPACE POD UID
```

`--inspect` verifies the exact container ID, Pod namespace/name/UID, running
machine container, Kata runtime type, bounded positive PID and sandbox ID. It
prints only `pid` and `sandbox_id`. `--machine` rechecks the current CRI identity
and PID before reading that machine's owned bundle and saved root. The bundle's
own Pod annotations and sandbox ID must agree. Namespace/name/UID values come
from the fenced allocation and observed Pod, never from a learner request.

`--inventory` independently lists all sandbox and container states, including
NOTREADY sandboxes created before a machine CID and EXITED/init containers.
Every record matching the exact Pod identity counts as present; malformed or
incomplete inventory is an error, never evidence of absence. Absence is used
only after fenced, non-forced API teardown; the two CRI lists are not an atomic
snapshot. The component does not stop/delete runtime objects.

The subprocess is fixed: pinned crictl 1.35.0, only `inspect -o json CID`,
`pods -o json` or `ps -a -o json`, the fixed Unix endpoint and a two-second RPC
timeout. Its environment is replaced, stderr is suppressed, stdout is capped
at 1 MiB and JSON depth at 32. A child is killed when its parent dies. Neither
unrelated runtime metadata nor credentials are returned.

`ROOT` is selected by the platform from the owned allocation, never by a lab
author. Linux `openat2` resolves absolute and relative paths, including ordinary
symlinks, inside that anchored root and rejects magic links. `read` first pins
and checks a regular inode, then reopens that descriptor through the observer's
own proc filesystem, avoiding a second learner-controlled path lookup. It
rejects FIFOs, devices and directories before an I/O-capable open. The caller's
limit must be 1–1,048,576 bytes. Oversized files and observed metadata changes
are rejected before emitting contents; this is not an atomic filesystem
snapshot. Every invocation has a five-second process deadline. Callers must
require exit status zero and discard output after any error or timeout.
`stat` reports the final symlink itself; `stat-follow` follows a contained link.
Both return JSON type, octal mode and numeric UID/GID. User-name lookup does not consult the observer's
account database. The process uses its existing permissions; it does not grant
itself capabilities. Unsupported `openat2` kernels fail closed.

Machine observations explicitly read the saved root filesystem, not the live
guest mount view. Known volatile paths (`/proc`, `/sys`, `/dev`, `/run` and
generated host/resolver files) and declared OCI mount destinations are refused,
including normalized trailing slashes and image symlink aliases. Guest-created
mounts, live kernel state, services and Docker state are not observed by a disk
check. This primitive does not qualify the complete VM driver, resource guards
or recovery, and a local-path PVC request is not a disk quota.

| Command | Exit status |
| --- | --- |
| Successful inspect/read/stat | `0` |
| Missing/inaccessible target path lookup | `2`, no file contents |
| File exceeds the byte limit | `3`, no file contents |
| Inventory proves no matching records | `0`, no output |
| Inventory finds matching records | `2`, no output |
| Runtime/ownership/protocol failure | `1`; retain booking when checking cleanup |
| Invalid command shape/arity | `64` |

A signal, deadline or transport failure is unavailable, never a successful file
observation or cleanup proof. Discard any output unless the command's expected
success status is confirmed; inventory's `2` means present, not missing.

CI runs `observer-smoke` with all capabilities dropped, no network, a read-only
root and an 8-MiB temporary filesystem. It checks contained symlinks, outward
symlinks/traversal, magic links, devices, FIFOs, oversized reads, invalid limits
and a racing symlink replacement. `bundle-smoke.sh` separately tests typed CRI
parsing, identities, saved-root mount exclusions and all-state inventory using
mocked crictl and a synthetic process-root tree, without network or capabilities.
Those tests do **not** establish real CRI or Kata qualification.
Local Kata validation additionally mounted an
owned volume in a learner VM and an independent observer: a guest overmount
changed the learner's view while the observer still read the original file;
the bounded reader rejected the guest-created outward symlink and FIFO.

## Pins

The base is `ubuntu:24.04` pinned by multi-architecture digest (the 24.04.5 build
of 2026-10-24). In `basic` and `systemd`, every tool
is an Ubuntu package, which takes the archive's current security updates at
build time, and the published image digest fixes the resulting contents.
The `docker` tier additionally downloads Docker's Noble repository signing key,
checks its SHA-256 and installs exact package versions from that signed archive.
Dependabot proposes base image updates weekly, once a release is 7 days old, on
the 24.04 LTS line; the next LTS is moved by hand.

## CI and publishing

CI builds and smoke-tests the image on native AMD64 and ARM64 runners. Pull
requests build without publishing. A push to `main` publishes
`ghcr.io/epr-consulting/lab-linux:<tier>-<full-commit-sha>` as a multi-platform
image. Deployments use the manifest digest, never a tag.

## Contract

The Pod starts `tini -- sleep infinity`, which is also the image's entrypoint and
command, and the terminal execs `bash` in it. The Pod runs the learner as:

- **root in a user namespace** (`hostUsers: false`): UID 0 in the Pod is an
  unprivileged user on the node. The image makes no other user; Ubuntu's own
  `ubuntu` (UID 1000) is removed, so a lab can create users freely;
- **unprivileged, with the container runtime's default capabilities** and never
  `SYS_ADMIN`. The tools need five: `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID` and
  `SETGID` (`useradd`, `su`, `sudo`, `cron` and `chown` work with just those).
  `ping` also needs `NET_RAW`, which its file capability asks for;
- **no network** beyond the Pod, so nothing in the image needs one at run time;
- **a writable root filesystem**, with home in `/root`. The platform writes
  workspace files into `/tmp/student/workspace`, as for lab-control
  (epr-consulting/backend#226), and `~/workspace` links there.

The image has no `VOLUME`, no `EXPOSE` and no lab content. Every image must pass
`linux-smoke` under that contract, run as the Pod's command starts it. CI runs it
twice, and so can you: under Docker's defaults (which lack `SYS_ADMIN`), and under
the five capabilities alone, where the test skips `ping`:

```sh
docker buildx build --build-context shell=control --target basic -t linux-test:basic linux
docker run --rm --network none linux-test:basic linux-smoke
docker run --rm --network none --cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE \
  --cap-add FOWNER --cap-add SETUID --cap-add SETGID linux-test:basic linux-smoke
```

`--build-context shell=control` supplies `control/history.bash`, so the history
contract stays in one place, as in [lab-project](../project/README.md). Neither
run uses `--userns`: user-namespace remapping is a Docker daemon setting, and the
Pod's `hostUsers: false` changes who root is on the node, not what the image
contains.

### What differs from lab-control's contract

lab-control's contract is that of a locked-down terminal for a student, and a
learner who is root on their own machine does not fit it:

| lab-control | lab-linux |
| --- | --- |
| UID/GID 1000, `HOME=/tmp/student` | root, `HOME=/root` |
| All capabilities dropped | the runtime's defaults without `SYS_ADMIN` |
| `no-new-privileges` | not set: `sudo` for a non-root user runs through setuid, so a Pod with `allowPrivilegeEscalation: false` cannot use it (the smoke test skips `sudo` when `no_new_privs` is set) |
| Read-only root, only `/tmp` writable | writable root: the learner edits `/etc` and installs files, and the session ends with the Pod |
| `control-smoke <tier>` | `linux-smoke` |
| The runner of hidden tests and an execute-only `bash` | neither: grading brings its own read-only static busybox, and root reads any file whatever its mode, so mode 0711 would protect nothing |
| The shell files `shell.bash`, `kube.bash`, `inputrc` and `vimrc.local` | only the history hook; the prompt is Ubuntu's `root@<pod>:~#` |

## Shell history

As in lab-control, interactive bash appends each finished command to
`/tmp/.mylabskills_history` after a `#<epoch seconds>` line: only the commands,
never their output, nothing typed after a space, no history expansion (a `!` means
what it means under `/bin/sh`), and the file is cut to its last 32 KiB once it
passes 64 KiB. The backend reads the end of that file when the learner shares their
recent commands with an AI hint (epr-consulting/backend#370).

`/etc/bash.bashrc` loads the hook. Root's own `~/.bashrc` runs after it and sets
`HISTCONTROL`, `HISTSIZE` and `HISTFILESIZE` again (it would, for one, drop a
repeated command), so `/root/.bashrc` loads the hook once more at its end. A
login shell reads both too. The smoke test checks the settings, a repeated
command, a login shell and the size.

Only root's shell writes the file. A shell of another user, from `su alice`, cannot
write the file root made, so its commands are not recorded.

## Man pages

The Ubuntu image drops man pages and diverts `man` to a notice that the system is
minimized. The build lifts the one dpkg exclude for `/usr/share/man`, installs
man-db and `manpages`, reinstalls the base packages whose commands labs use (bash,
coreutils, util-linux, tar, apt, dpkg and the others in the Dockerfile) so their
pages exist, removes the diversion and the `unminimize` package. The smoke test
checks that `man` finds the pages of the tools a lab names.

## What this image does not do

- **It runs no daemon.** There is no systemd, and nothing starts `cron` or any
  other service: run `cron` (it forks) when a lab needs it. A Linux lab that needs
  systemd or Docker has its own image (lab-images#15).
- **It cannot do what the Pod has no capability for**: `mount`, `hostname NAME`,
  `sysctl -w`, `ip addr add` and loading modules fail, and no firewall tool
  (`iptables`, `nft`) is installed.
- **It has no network use at run time.** `apt` has no package lists (the build
  removes them) and would have no network to read them from.
- **It carries no lab content**: no users, files, questions, answers or grading
  logic. The smoke test fails if `/home`, `/srv`, `/opt`, `/mnt`, `/media`,
  `/workspace` or `/var/tmp` hold anything, `/tmp` holds more than the empty
  workspace, or `/root` holds more than the shell's two dotfiles and the link to
  the workspace, or the image has a user beyond the system ones.
