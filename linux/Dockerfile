# syntax=docker/dockerfile:1
# lab-linux: the machine of a Linux basic lab (epr-consulting/lab-images#15), one
# Kubernetes Pod per session that the learner's terminal execs bash in. Tools
# only: no lab content, answer or grading logic goes into this file.
#
# The learner's history hook comes from the control image's directory, so the
# history contract of a terminal stays in one place:
#   docker buildx build --build-context shell=control --target basic linux
#
# Ubuntu 24.04.5 LTS, the build of 2026-10-24, pinned by multi-architecture digest.
FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852 AS basic

# The Ubuntu image drops man pages, and a Linux admin looks things up with man.
# So lift that one dpkg exclude (documentation and translations stay out), install
# man-db and reinstall the base packages whose commands a lab uses, so their
# pages are there too. The image also diverts /usr/bin/man to a notice that the
# system is minimized; drop that diversion and unminimize, which no longer applies.
# Nothing else is installed: no systemd, no compiler. cron needs a sysusers tool
# and would take systemd itself, the first of its alternatives, so the standalone
# one is named. bind9-dnsutils is what the transitional dnsutils package installs
# (dig, nslookup, host). The install leaves an empty /root/.ssh behind; ssh makes
# it when a learner needs it.
RUN sed -i '\#^path-exclude=/usr/share/man/\*$#d' /etc/dpkg/dpkg.cfg.d/excludes \
    && ! grep -q /usr/share/man /etc/dpkg/dpkg.cfg.d/excludes \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --reinstall \
        tini bash bash-completion coreutils findutils grep sed gawk less vim nano \
        tar gzip xz-utils zip unzip \
        procps psmisc iproute2 iputils-ping bind9-dnsutils \
        passwd login sudo acl attr file man-db manpages systemd-standalone-sysusers cron logrotate rsync openssh-client \
        jq curl ca-certificates locales tzdata \
        util-linux mount bsdutils diffutils e2fsprogs hostname ncurses-bin sysvinit-utils debianutils apt dpkg \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /usr/bin/man \
    && dpkg-divert --quiet --remove --rename /usr/bin/man \
    && DEBIAN_FRONTEND=noninteractive apt-get purge -y unminimize \
    && rm -rf /root/.ssh \
    && userdel --remove ubuntu

# Interactive bash loads bash-completion and keeps the learner's command history
# in a bounded file in /tmp, as in lab-control (epr-consulting/backend#370).
# Root's own ~/.bashrc runs after /etc/bash.bashrc and sets HISTCONTROL,
# HISTSIZE and HISTFILESIZE again, so the hook is loaded once more at its end.
COPY --from=shell history.bash /etc/mylabskills/history.bash
RUN printf '%s\n' '' \
    '. /usr/share/bash-completion/bash_completion' \
    '. /etc/mylabskills/history.bash' >> /etc/bash.bashrc \
    && printf '%s\n' '' \
    '# The platform reads the command history this hook writes; keep its settings.' \
    '. /etc/mylabskills/history.bash' >> /root/.bashrc

# A UTF-8 locale that needs no locale-gen, and a terminal type with colours, as in
# lab-control. The learner is root, so their home is /root.
ENV LANG=C.UTF-8 TERM=xterm-256color
WORKDIR /root
# The platform places and grades workspace files in /tmp/student/workspace, as in
# lab-control (epr-consulting/backend#226); root's ~/workspace is the same place.
RUN mkdir -p /tmp/student/workspace && ln -s /tmp/student/workspace /root/workspace
LABEL org.opencontainers.image.source="https://github.com/epr-consulting/lab-images"
COPY --chmod=0755 smoke.sh /usr/local/bin/linux-smoke
# The Pod's command is "tini -- sleep infinity"; the image starts the same way.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]

# These tiers run only inside the platform's Kata VM. In particular, they must
# never be launched as privileged runc containers on an execution host.
FROM basic AS systemd-base
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/machine-id /var/lib/dbus/machine-id \
    && touch /etc/machine-id \
    && ln -s /etc/machine-id /var/lib/dbus/machine-id
ENV container=kata
COPY --chmod=0755 vm-init.sh /usr/local/sbin/mylabskills-vm-init
COPY --chmod=0755 vm-smoke.sh /usr/local/bin/linux-vm-smoke
# Live checks (systemd units, kernel settings, AppArmor, ports; backend #468)
# read /proc, /sys and systemd's files with this static BusyBox, never with the
# learner's coreutils. The learner is root here and could still replace it: the
# product accepts that for live state, which nothing outside the VM can see.
COPY --from=docker.io/library/busybox@sha256:f6a95d611e0a8780fabdb2aec43e31275b2720dfefa3e41b16835bfc42454478 /bin/busybox /usr/lib/mylabskills/tools/busybox
RUN cd /usr/lib/mylabskills/tools \
    && for applet in $(./busybox --list); do [ "$applet" = busybox ] || ln -s busybox "$applet"; done \
    && ./head -c 1 /proc/self/status >/dev/null \
    && ./find /etc -mindepth 1 -maxdepth 1 -path '/etc/*' >/dev/null
STOPSIGNAL SIGRTMIN+3
ENTRYPOINT ["/usr/local/sbin/mylabskills-vm-init"]
CMD []

# Resolve image-time caches once, while the filesystem is local to the build.
# Otherwise every fresh VM walks /usr over virtiofs before sysinit can finish.
# Keep normal boot tmpfiles and all services enabled; stamp only after updating.
FROM systemd-base AS systemd
RUN ldconfig \
    && systemd-sysusers \
    && journalctl --update-catalog \
    && /usr/lib/systemd/systemd-update-done

FROM systemd-base AS docker
# The same pinned Noble packages and signing-key checksum as the reviewed
# infrastructure Docker installation. No network listener or credentials.
RUN curl --fail --silent --show-error --location https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && echo '1500c1f56fa9e26b9b8f42452a553675796ade0807cdce11975eb98170b3a570  /etc/apt/keyrings/docker.asc' | sha256sum -c - \
    && printf 'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: noble\nComponents: stable\nArchitectures: %s\nSigned-By: /etc/apt/keyrings/docker.asc\n' "$(dpkg --print-architecture)" > /etc/apt/sources.list.d/docker.sources \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        docker-ce=5:29.8.1-1~ubuntu.24.04~noble \
        docker-ce-cli=5:29.8.1-1~ubuntu.24.04~noble \
        containerd.io=2.3.6-1~ubuntu.24.04~noble \
        docker-buildx-plugin=0.39.1-1~ubuntu.24.04~noble \
        docker-compose-plugin=5.8.1-1~ubuntu.24.04~noble \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /etc/docker \
    && printf '%s\n' '{"storage-driver":"vfs"}' > /etc/docker/daemon.json \
    && systemctl enable docker.service containerd.service
RUN ldconfig \
    && systemd-sysusers \
    && journalctl --update-catalog \
    && /usr/lib/systemd/systemd-update-done

FROM basic AS observer-build
ARG TARGETARCH
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc libc6-dev linux-libc-dev libjson-c-dev \
    && rm -rf /var/lib/apt/lists/*
COPY file-observer.c /src/file-observer.c
COPY runtime-inventory.c runtime-inventory.h /src/
RUN gcc -std=c17 -O2 -Wall -Wextra -Werror -Wconversion -Wformat=2 \
    -fstack-protector-strong -D_FORTIFY_SOURCE=3 -static \
    /src/file-observer.c /src/runtime-inventory.c -ljson-c -lm -o /mls-file-observer
RUN case "$TARGETARCH" in \
        amd64) checksum=2e141e5b22cb189c40365a11807d69b76b9b3caced89fac2f4ec879408ce2177 ;; \
        arm64) checksum=519071de89b64c43e2a1661bb5489c6c3fd5e9e5fcef75e50e542b0c891f1118 ;; \
        *) exit 1 ;; \
    esac \
    && curl --fail --silent --show-error --location "https://github.com/kubernetes-sigs/cri-tools/releases/download/v1.35.0/crictl-v1.35.0-linux-$TARGETARCH.tar.gz" -o /tmp/crictl.tar.gz \
    && echo "$checksum  /tmp/crictl.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/crictl.tar.gz -C / crictl

# This observer runs outside the learner VM, with only the exact owned volume
# mounted read-only, no service token, and no writable root or network.
FROM docker.io/library/busybox@sha256:a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4 AS observer
COPY --from=observer-build /mls-file-observer /usr/local/bin/mls-file-observer
COPY --from=observer-build /crictl /usr/local/bin/crictl
COPY --chmod=0755 observer-smoke.sh /usr/local/bin/observer-smoke
ENTRYPOINT ["/usr/local/bin/mls-file-observer"]

# Keep an unqualified build's historical Linux-basic behavior.
FROM basic AS default
