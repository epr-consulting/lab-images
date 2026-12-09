# syntax=docker/dockerfile:1
FROM docker:29-cli@sha256:eccaacfeed644c7de222ff047483568cb988dde95476fbaaf10ea2d04921bb66 AS docker-tools
FROM golang:1.27-trixie@sha256:9baa6b4187bbb98d240372a8a235ac0bb6b5ddd52bba1431dc2f7c0705862728 AS go-tools
FROM node:26-trixie-slim@sha256:e4db4c914bf8ad241bd24804fc25d272d89bad97e68cdc8a1414862790a02c39 AS node-tools
FROM rust:1.100.1-slim-trixie@sha256:391b75c3f92c9be38199a8c5b93a4e05394f1b33e288aac99f327706f918a578 AS rust-tools

# The hidden-test runner (epr-consulting/backend#486): a static program with no
# dependency, built once here and copied into the base of every tier. The
# project/ images build the same source from this directory. It must stay
# static: it runs from an execute-only file, so it cannot load a library.
FROM go-tools AS hidden-test
WORKDIR /src
COPY hidden-test/ /src/
ENV GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly" CGO_ENABLED=0
RUN --network=none test -z "$(gofmt -l .)" && go vet ./... \
    && go build -ldflags='-s -w -buildid=' -o /out/mls-hidden-test . \
    && ldd /out/mls-hidden-test 2>&1 | grep -q 'not a dynamic executable' \
    && ! grep -aq MLS_HIDDEN_TEST_ /out/mls-hidden-test
# Its tests, run as the learner runs: UID 1000, with the images' execute-only
# bash installed at its path. CI builds this target on its own.
FROM hidden-test AS hidden-test-tests
RUN install -D -m 0711 -o root -g root /usr/bin/bash /usr/local/libexec/mls-bash
USER 1000:1000
ENV HOME=/tmp GOCACHE=/tmp/gocache
RUN --network=none --mount=type=tmpfs,target=/tmp go test -count=1 ./...

FROM debian:trixie-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2 AS base
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash bash-completion ca-certificates curl openssl vim nano git procps iproute2 iputils-ping \
    dnsutils netcat-openbsd less jq tini \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 1000 student \
    && useradd --uid 1000 --gid 1000 --home-dir /tmp/student --shell /bin/bash student
# The bash that runs a hidden test: a copy the learner's user can execute but
# not read, so the process it starts is not dumpable and no process of that user
# can read its descriptors or memory (epr-consulting/backend#486).
RUN install -D -m 0711 -o root -g root /usr/bin/bash /usr/local/libexec/mls-bash
COPY vimrc.local /etc/vim/vimrc.local
# Interactive bash loads bash-completion and keeps the learner's command history
# in a bounded file in /tmp. The learner's colours, prompt, readline settings
# and kubectl setup come with it.
COPY history.bash shell.bash kube.bash inputrc /etc/mylabskills/
RUN printf '%s\n' '' \
    '. /usr/share/bash-completion/bash_completion' \
    '. /etc/mylabskills/history.bash' \
    '. /etc/mylabskills/shell.bash' \
    '. /etc/mylabskills/kube.bash' >> /etc/bash.bashrc
# Backend mounts only /tmp writable. Shells/tools must not try to modify /root.
ENV HOME=/tmp/student XDG_CONFIG_HOME=/tmp/student/.config XDG_CACHE_HOME=/tmp/student/.cache \
    XDG_DATA_HOME=/tmp/student/.local/share TERM=xterm-256color
ENV LANG=C.UTF-8 COLORTERM=truecolor INPUTRC=/etc/mylabskills/inputrc
WORKDIR /tmp
LABEL org.opencontainers.image.source="https://github.com/epr-consulting/lab-images"
COPY smoke.sh /usr/local/bin/control-smoke
# The runner of hidden tests, at a fixed path on the read-only root and, like
# the bash above, executable but not readable by the learner, and its smoke
# test, which control-smoke runs.
COPY --from=hidden-test --chmod=0711 /out/mls-hidden-test /usr/local/bin/mls-hidden-test
COPY --chmod=0755 hidden-test/smoke.sh /usr/local/bin/hidden-test-smoke
USER 1000:1000
CMD ["sleep", "infinity"]

FROM base AS downloads
USER root
RUN apt-get update && apt-get install -y --no-install-recommends python3 && rm -rf /var/lib/apt/lists/*
COPY download.py /download.py
ARG TARGETARCH

FROM downloads AS kubernetes-downloads
RUN python3 /download.py k8s "$TARGETARCH" /out
FROM base AS k8s
COPY --from=kubernetes-downloads /out/ /usr/local/bin/
USER root
# The tools write their own bash completions. bash-completion loads each on the
# first Tab. A tmpfs over /tmp keeps what a tool writes under HOME out of the layer.
RUN --network=none --mount=type=tmpfs,target=/tmp set -e; \
    for tool in kubectl helm k9s; do \
      "$tool" completion bash >"/usr/share/bash-completion/completions/$tool"; \
    done
USER 1000:1000

FROM downloads AS agent-downloads
RUN python3 /download.py agent "$TARGETARCH" /out
FROM base AS agent
COPY --from=agent-downloads /out/ /usr/local/bin/
USER root
RUN --network=none --mount=type=tmpfs,target=/tmp set -e; \
    for tool in kubectl helm k9s kubectl-ai k8sgpt kubernetes-mcp-server; do \
      "$tool" completion bash >"/usr/share/bash-completion/completions/$tool"; \
    done
USER 1000:1000

FROM base AS docker
COPY --from=docker-tools /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-tools /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
USER root
RUN --network=none --mount=type=tmpfs,target=/tmp \
    docker completion bash >/usr/share/bash-completion/completions/docker
USER 1000:1000

FROM base AS linux
USER root
RUN apt-get update && apt-get install -y --no-install-recommends systemd systemd-sysv util-linux \
    && rm -rf /var/lib/apt/lists/*
USER 1000:1000

FROM downloads AS editor-downloads
RUN python3 /download.py dev "$TARGETARCH" /out
FROM base AS dev
USER root
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv build-essential pkg-config libssl-dev \
    && rm -rf /var/lib/apt/lists/*
COPY --from=go-tools /usr/local/go/ /usr/local/go/
COPY --from=node-tools /usr/local/bin/node /usr/local/bin/node
COPY --from=node-tools /usr/local/lib/node_modules/ /usr/local/lib/node_modules/
COPY --from=rust-tools /usr/local/cargo/ /opt/cargo/
COPY --from=rust-tools /usr/local/rustup/ /opt/rustup/
COPY --from=editor-downloads /out/ /opt/code-server/
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s /usr/local/lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && ln -s /opt/code-server/bin/code-server /usr/local/bin/code-server
ENV PATH=/opt/cargo/bin:/usr/local/go/bin:$PATH RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/tmp/student/.cargo GOPATH=/tmp/student/go GOCACHE=/tmp/student/.cache/go-build \
    GOTOOLCHAIN=local PYTHONDONTWRITEBYTECODE=1
RUN --network=none --mount=type=tmpfs,target=/tmp set -e; \
    rustup completions bash rustup >/usr/share/bash-completion/completions/rustup; \
    rustup completions bash cargo >/usr/share/bash-completion/completions/cargo; \
    npm completion >/usr/share/bash-completion/completions/npm
USER 1000:1000
