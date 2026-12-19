# syntax=docker/dockerfile:1
# lab-kubernetes-node: the machine of a Kubernetes practice lab (CKA, CKS), one
# unprivileged Pod under the Sysbox runtime that runs a single-node cluster of its
# own. Tools only: no lab content, answer or grading logic goes into this file.
#
# The learner's history hook comes from the control image's directory, so the
# history contract of a terminal stays in one place:
#   docker buildx build --build-context shell=control kubernetes-node
#
# Ubuntu 24.04.5 LTS, the build of 2026-10-24, pinned by multi-architecture
# digest: the same as lab-linux.
FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852 AS fetch
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl skopeo bzip2 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY download.sh versions.env pins.sha256 images.lock ./

# Every download is checked against pins.sha256 or images.lock (see download.sh).
FROM fetch AS binaries
ARG TARGETARCH
RUN ./download.sh binaries /out

FROM fetch AS images
ARG TARGETARCH
RUN ./download.sh images /out

FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852

# What a node needs beyond systemd: the commands kubeadm's preflight checks and
# kube-proxy call (iptables, conntrack, socat, ebtables, ethtool), the tools a
# practice machine needs (jq, vim, curl, openssl) and a shell as in lab-linux.
# apparmor and apparmor-utils are the CKS tooling (apparmor_parser, aa-status); what
# the kernel lets a Pod do with them is qualified separately. The Ubuntu image drops man pages and carries no editors; this adds neither.
# The Docker apt repository's signing key is pinned by checksum, as in the lab-linux
# docker tier, for containerd.io (containerd and runc, one version for both
# architectures).
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus \
        bash bash-completion coreutils findutils grep sed gawk less vim \
        tar gzip xz-utils procps psmisc iproute2 iputils-ping netcat-openbsd \
        iptables conntrack socat ebtables ethtool kmod \
        jq curl openssl ca-certificates tzdata \
        apparmor apparmor-utils \
    && curl --fail --silent --show-error --location https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && echo '1500c1f56fa9e26b9b8f42452a553675796ade0807cdce11975eb98170b3a570  /etc/apt/keyrings/docker.asc' | sha256sum -c - \
    && printf 'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: noble\nComponents: stable\nArchitectures: %s\nSigned-By: /etc/apt/keyrings/docker.asc\n' "$(dpkg --print-architecture)" > /etc/apt/sources.list.d/docker.sources \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        containerd.io=2.3.6-1~ubuntu.24.04~noble \
    && rm -rf /var/lib/apt/lists/* \
    && userdel --remove ubuntu \
    && rm -f /etc/machine-id /var/lib/dbus/machine-id \
    && touch /etc/machine-id \
    && ln -s /etc/machine-id /var/lib/dbus/machine-id

# Binaries (kubeadm, kubelet, kubectl, etcdctl, etcdutl, crictl, the CNI plugins,
# the staged upgrade in /opt/upgrade/<version>) and the image tarballs in
# /opt/images. Two COPYs, so a changed image does not repeat the first.
COPY --from=binaries /out/ /
COPY --from=images /out/ /

COPY versions.env /etc/mls/node.env
COPY containerd/config.toml /etc/containerd/config.toml
COPY systemd/kubelet.service systemd/mls-cluster-init.service /usr/lib/systemd/system/
COPY systemd/10-kubeadm.conf /usr/lib/systemd/system/kubelet.service.d/10-kubeadm.conf
COPY systemd/20-mls.conf /usr/lib/systemd/system/kubelet.service.d/20-mls.conf
COPY --chmod=0755 scripts/mls-wait-cluster /usr/local/bin/mls-wait-cluster
COPY --chmod=0755 scripts/mls-cluster-init /usr/local/sbin/mls-cluster-init
COPY --chmod=0755 scripts/mls-join-worker scripts/mls-join-info /usr/local/bin/
COPY --chmod=0755 scripts/mls-qualify /usr/local/bin/kubernetes-node-qualify
COPY --chmod=0755 smoke.sh /usr/local/bin/kubernetes-node-smoke

# containerd's pause image is the one kubeadm expects of this version; crictl
# talks to containerd; the systemd units that make no sense in a Pod are masked
# (devices, the clock and the console belong to the host); the cluster's own
# services start at boot (kubelet waits for kubeadm to write its configuration,
# see 20-mls.conf); kubectl gets bash completion, and the shell the usual k alias
# below. Like the lab-linux systemd tiers, the image-time caches are resolved here
# so that a fresh Pod does not rebuild them.
RUN . /etc/mls/node.env \
    && sed -i "s|@PAUSE_IMAGE@|$PAUSE_IMAGE|" /etc/containerd/config.toml \
    && ! grep -q @ /etc/containerd/config.toml \
    && printf '%s\n' 'runtime-endpoint: unix:///run/containerd/containerd.sock' 'image-endpoint: unix:///run/containerd/containerd.sock' > /etc/crictl.yaml \
    && systemctl mask systemd-udevd.service systemd-udev-trigger.service systemd-udevd-control.socket systemd-udevd-kernel.socket \
        systemd-timesyncd.service systemd-networkd.service systemd-resolved.service systemd-remount-fs.service \
        getty.target console-getty.service getty@tty1.service serial-getty@ttyS0.service \
        apt-daily.timer apt-daily-upgrade.timer e2scrub_all.timer motd-news.timer \
    && systemctl enable containerd.service kubelet.service mls-cluster-init.service \
    && kubectl completion bash > /usr/share/bash-completion/completions/kubectl \
    && ldconfig \
    && systemd-sysusers \
    && journalctl --update-catalog \
    && /usr/lib/systemd/systemd-update-done

# Interactive bash loads bash-completion and keeps the learner's command history
# in a bounded file in /tmp, as in lab-control (epr-consulting/backend#370).
# Root's own ~/.bashrc runs after /etc/bash.bashrc and sets HISTCONTROL,
# HISTSIZE and HISTFILESIZE again, so the hook is loaded once more at its end.
COPY --from=shell history.bash /etc/mylabskills/history.bash
RUN printf '%s\n' '' \
    '. /usr/share/bash-completion/bash_completion' \
    'alias k=kubectl' \
    'complete -o default -F __start_kubectl k' \
    '. /etc/mylabskills/history.bash' >> /etc/bash.bashrc \
    && printf '%s\n' '' \
    '# The platform reads the command history this hook writes; keep its settings.' \
    '. /etc/mylabskills/history.bash' >> /root/.bashrc

# A UTF-8 locale that needs no locale-gen, and a terminal type with colours, as in
# lab-linux. The learner is root, so their home is /root. The workspace is where
# the platform places and grades files, as in lab-linux.
ENV LANG=C.UTF-8 TERM=xterm-256color
WORKDIR /root
RUN mkdir -p /tmp/student/workspace && ln -s /tmp/student/workspace /root/workspace
LABEL org.opencontainers.image.source="https://github.com/epr-consulting/lab-images"

# systemd is PID 1, as Sysbox runs it (container=docker selects its container
# mode, SIGRTMIN+3 is its clean shutdown). This image only runs as a Sysbox Pod
# (runtime class sysbox-runc, hostUsers: false): never start it as a privileged
# runc container on a shared host or CI runner.
ENV container=docker
STOPSIGNAL SIGRTMIN+3
ENTRYPOINT ["/sbin/init"]
