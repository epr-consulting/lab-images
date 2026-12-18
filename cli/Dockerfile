# syntax=docker/dockerfile:1
# lab-cli: the vCluster and Helm CLIs the MyLabSkills lab worker uses to create
# and manage lab environments, rebuilt from their exact upstream sources with a
# patched Go toolchain. The image holds only the two binaries, at its root.
# Build context: this directory; no stage reads a file from it.

# The upstream v0.37.2 release CLI predates fixes now present in Loft's public
# source mirror. Build that CLI from the exact upstream security-update commit
# with a patched Go toolchain, and embed the exact v0.37.2 chart so the
# default-deny lab worker never downloads a chart at runtime.
FROM --platform=$BUILDPLATFORM golang:1.26.12-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS vcluster-builder
ENV GOTOOLCHAIN=local GOMAXPROCS=4
ARG TARGETOS=linux
ARG TARGETARCH
ARG VCLUSTER_VERSION=0.37.2
ARG VCLUSTER_SOURCE_COMMIT=5d9d4284012e635f433edc8ea442799ca868d674
ARG VCLUSTER_SOURCE_SHA256=115b12724f7e68900903272b2e99757d981571242d5ed499902abfabec1ded86
ARG VCLUSTER_CHART_SHA256=0e3e1df3802a1199653930cfadcf52ba309ea7d5282a1a8541452bea8a9cf707
ARG CLI_X_NET_VERSION=v0.64.0
ARG CLI_COMPRESS_VERSION=v1.20.2
ARG CLI_GO_JOSE_VERSION=v4.1.6
WORKDIR /src
RUN test "$TARGETOS" = "linux" && \
    case "$TARGETARCH" in amd64|arm64) ;; *) exit 1 ;; esac && \
    test "$VCLUSTER_VERSION" = "0.37.2" && \
    test "$VCLUSTER_SOURCE_COMMIT" = "5d9d4284012e635f433edc8ea442799ca868d674" && \
    test "$VCLUSTER_SOURCE_SHA256" = "115b12724f7e68900903272b2e99757d981571242d5ed499902abfabec1ded86" && \
    test "$VCLUSTER_CHART_SHA256" = "0e3e1df3802a1199653930cfadcf52ba309ea7d5282a1a8541452bea8a9cf707" && \
    curl -fL --retry 3 -o /tmp/vcluster-source.tar.gz \
      "https://codeload.github.com/loft-sh/vcluster/tar.gz/${VCLUSTER_SOURCE_COMMIT}" && \
    echo "$VCLUSTER_SOURCE_SHA256  /tmp/vcluster-source.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/vcluster-source.tar.gz --strip-components=1 && \
    rm /tmp/vcluster-source.tar.gz pkg/embed/chart/gitkeep.tgz && \
    curl -fL --retry 3 -o "pkg/embed/chart/vcluster-${VCLUSTER_VERSION}.tgz" \
      "https://charts.loft.sh/charts/vcluster-${VCLUSTER_VERSION}.tgz" && \
    echo "$VCLUSTER_CHART_SHA256  pkg/embed/chart/vcluster-${VCLUSTER_VERSION}.tgz" | sha256sum -c -
# Patch only the vendored golang.org/x modules. The mirror's test-only module
# graph includes private repositories; rebuilding that graph requires
# credentials. x/net v0.64.0 (CVE-2026-78661: a denial of service through
# crafted HTML; CVE-2026-97044 and CVE-2026-97047: unbounded IDNA conversion
# and HTTP/2 trailers) moves with x/sys v0.50.0, x/term v0.48.0 and x/text
# v0.44.0; all keep the Go 1.26.0 floor. x/crypto stays at v0.58.0: v0.59.0
# removed openpgp, which vCluster's vendored go-github and ocicrypt import,
# and none of the x/net packages vCluster builds use x/crypto.
# Go 1.26.12 fixes the same issues in the standard library, and
# CVE-2026-97048, CVE-2026-97049 and CVE-2026-97053. Download outside that graph
# through Go's checksum database, then verify the exact module selected by the
# offline build. No private credential is needed.
RUN test "$CLI_X_NET_VERSION" = "v0.64.0" && \
    for raise in "net v0.59.0 ${CLI_X_NET_VERSION}" "crypto v0.57.0 v0.58.0" "sys v0.48.0 v0.50.0" \
                 "term v0.46.0 v0.48.0" "text v0.42.0 v0.44.0"; do \
      set -- $raise && module="golang.org/x/$1" && \
      test "$(go list -mod=vendor -m "$module")" = "$module $2" && \
      (cd /tmp && GOWORK=off go mod download "$module@$3") && \
      go mod edit "-require=$module@$3" && \
      sed -i "s|# $module $2|# $module $3|" vendor/modules.txt && \
      rm -rf "vendor/$module" && \
      cp -a "$(go env GOMODCACHE)/$module@$3" "vendor/$module" && \
      test "$(go list -mod=vendor -m "$module")" = "$module $3" || exit 1; \
    done
# Patch the vendored compression module the same way (CVE-2026-63209,
# CVE-2026-116591). v1.20.2 has no dependencies; its Go floor is 1.25, which
# the vendored `## explicit` marker records (the build uses a newer Go). It
# adds internal packages, so its vendored package list is rewritten from the
# module's own directories.
RUN test "$CLI_COMPRESS_VERSION" = "v1.20.2" && \
    test "$(go list -mod=vendor -m github.com/klauspost/compress)" = "github.com/klauspost/compress v1.18.5" && \
    (cd /tmp && GOWORK=off go mod download "github.com/klauspost/compress@${CLI_COMPRESS_VERSION}") && \
    go mod edit "-require=github.com/klauspost/compress@${CLI_COMPRESS_VERSION}" && \
    sed -i "s|# github.com/klauspost/compress v1.18.5|# github.com/klauspost/compress ${CLI_COMPRESS_VERSION}|" vendor/modules.txt && \
    sed -i "/^# github.com\/klauspost\/compress ${CLI_COMPRESS_VERSION}\$/{n;s|^## explicit; go 1\.[0-9]*\$|## explicit; go 1.25|}" vendor/modules.txt && \
    rm -rf vendor/github.com/klauspost/compress && \
    cp -a "$(go env GOMODCACHE)/github.com/klauspost/compress@${CLI_COMPRESS_VERSION}" vendor/github.com/klauspost/compress && \
    chmod -R u+w vendor/github.com/klauspost/compress && \
    (cd vendor/github.com/klauspost/compress && find . -name '*.go' ! -name '*_test.go' ! -path '*/testdata/*' ! -path '*/_*' -exec dirname {} \; | sort -u | sed 's|^\.|github.com/klauspost/compress|') > /tmp/compress-packages && \
    awk -v list=/tmp/compress-packages 'skip && /^# /{skip=0} skip{next} {print} /^## explicit/ && prev ~ /^# github.com\/klauspost\/compress /{while ((getline line < list) > 0) print line; skip=1} {prev=$0}' vendor/modules.txt > /tmp/modules.txt && \
    mv /tmp/modules.txt vendor/modules.txt && \
    test "$(go list -mod=vendor -m github.com/klauspost/compress)" = "github.com/klauspost/compress ${CLI_COMPRESS_VERSION}"
# Patch the vendored JOSE module the same way (CVE-2026-116587: a denial of
# service through crafted RSA parameters in a JWK). v4.1.6 has no dependencies
# and keeps v4.1.4's Go floor, so the vendored graph stays valid.
RUN test "$CLI_GO_JOSE_VERSION" = "v4.1.6" && \
    test "$(go list -mod=vendor -m github.com/go-jose/go-jose/v4)" = "github.com/go-jose/go-jose/v4 v4.1.4" && \
    (cd /tmp && GOWORK=off go mod download "github.com/go-jose/go-jose/v4@${CLI_GO_JOSE_VERSION}") && \
    go mod edit "-require=github.com/go-jose/go-jose/v4@${CLI_GO_JOSE_VERSION}" && \
    sed -i "s|# github.com/go-jose/go-jose/v4 v4.1.4|# github.com/go-jose/go-jose/v4 ${CLI_GO_JOSE_VERSION}|" vendor/modules.txt && \
    rm -rf vendor/github.com/go-jose/go-jose/v4 && \
    cp -a "$(go env GOMODCACHE)/github.com/go-jose/go-jose/v4@${CLI_GO_JOSE_VERSION}" vendor/github.com/go-jose/go-jose/v4 && \
    test "$(go list -mod=vendor -m github.com/go-jose/go-jose/v4)" = "github.com/go-jose/go-jose/v4 ${CLI_GO_JOSE_VERSION}"
RUN --network=none CGO_ENABLED=0 GOOS="$TARGETOS" GOARCH="$TARGETARCH" \
    go build -buildvcs=false -trimpath -mod=vendor -tags embed_chart \
      -ldflags "-s -w -X main.version=${VCLUSTER_VERSION} -X github.com/loft-sh/vcluster/pkg/telemetry.SyncerVersion=${VCLUSTER_VERSION}" \
      -o /usr/local/bin/vcluster ./cmd/vclusterctl && \
    case "$TARGETARCH" in \
      amd64) VCLUSTER_BINARY_SHA256=7d1a5402fbe349762d7eb628e46b291358dc596d4f8438fd0a177c4a3a2069d3 ;; \
      arm64) VCLUSTER_BINARY_SHA256=439f011fcac4281be423c15c07dc30f56dbbc1e74571f026a4bcd0b4b58cacc6 ;; \
    esac && \
    echo "$VCLUSTER_BINARY_SHA256  /usr/local/bin/vcluster" | sha256sum -c -

FROM --platform=$BUILDPLATFORM golang:1.26.12-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS helm-builder
ENV GOTOOLCHAIN=local GOMAXPROCS=4
ARG TARGETOS=linux
ARG TARGETARCH
ARG HELM_VERSION=3.22.0
ARG CLI_X_NET_VERSION=v0.64.0
ARG HELM_SOURCE_COMMIT=144ca65f8501953fa8b41cd1d37c7223051c85b7
ARG HELM_SOURCE_SHA256=b418a3db1021d5ec9b4f906da1b0a97ce85fab319d89a7046842feef8e00eeba
WORKDIR /src
RUN test "$TARGETOS" = "linux" && \
    case "$TARGETARCH" in amd64|arm64) ;; *) exit 1 ;; esac && \
    test "$HELM_VERSION" = "3.22.0" && \
    test "$HELM_SOURCE_COMMIT" = "144ca65f8501953fa8b41cd1d37c7223051c85b7" && \
    test "$HELM_SOURCE_SHA256" = "b418a3db1021d5ec9b4f906da1b0a97ce85fab319d89a7046842feef8e00eeba" && \
    curl -fL --retry 3 -o /tmp/helm-source.tar.gz \
      "https://codeload.github.com/helm/helm/tar.gz/${HELM_SOURCE_COMMIT}" && \
    echo "$HELM_SOURCE_SHA256  /tmp/helm-source.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/helm-source.tar.gz --strip-components=1 && \
    rm /tmp/helm-source.tar.gz && \
    test "$CLI_X_NET_VERSION" = "v0.64.0" && \
    go get "golang.org/x/net@${CLI_X_NET_VERSION}" && \
    go mod download && go mod verify && \
    test "$(go list -mod=readonly -m golang.org/x/net)" = "golang.org/x/net ${CLI_X_NET_VERSION}"
# Match the release Makefile's Kubernetes 1.37 compatibility constants.
RUN --network=none CGO_ENABLED=0 GOOS="$TARGETOS" GOARCH="$TARGETARCH" \
    go build -buildvcs=false -trimpath -mod=readonly \
      -ldflags "-s -w -X helm.sh/helm/v3/internal/version.version=v${HELM_VERSION} -X helm.sh/helm/v3/internal/version.gitCommit=${HELM_SOURCE_COMMIT} -X helm.sh/helm/v3/internal/version.gitTreeState=clean -X helm.sh/helm/v3/pkg/lint/rules.k8sVersionMajor=1 -X helm.sh/helm/v3/pkg/lint/rules.k8sVersionMinor=37 -X helm.sh/helm/v3/pkg/chartutil.k8sVersionMajor=1 -X helm.sh/helm/v3/pkg/chartutil.k8sVersionMinor=37" \
      -o /usr/local/bin/helm ./cmd/helm && \
    case "$TARGETARCH" in \
      amd64) HELM_BINARY_SHA256=08026bda4abf177bb15b35828cadc47b7801483b8459d76f5181f6128cfbb213 ;; \
      arm64) HELM_BINARY_SHA256=d2a0a5e3b25c03823bd93ab024ba8cac42b90673fb25fac796c212062cbcd262 ;; \
    esac && \
    echo "$HELM_BINARY_SHA256  /usr/local/bin/helm" | sha256sum -c -

# The published image: the two binaries at its root.
FROM scratch AS cli
COPY --from=vcluster-builder /usr/local/bin/vcluster /vcluster
COPY --from=helm-builder /usr/local/bin/helm /helm

