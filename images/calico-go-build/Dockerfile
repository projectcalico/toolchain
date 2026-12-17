# calico/go-build
#
# The image is built as one layer per component rather than one squashed layer,
# so that a change to one component only changes (and only re-downloads) that
# component's layer:
#
#   - "base" is AlmaLinux with the general system packages. Its layer depends on
#     the AlmaLinux layer, so it is a normal RUN layer.
#   - Every other component is built in its own stage into /out and added with
#     COPY --link. A --link layer does not depend on the layers below it, so its
#     digest stays the same as long as its own stage is cached, even when the
#     base or another component is rebuilt.
#
# For the cache keys to stay independent, each stage only declares the ARGs it
# uses. Versions come in as build args (the Makefile reads them from
# versions.yaml) rather than by copying versions.yaml into a stage, which would
# make every stage depend on every version.
#
# Stages that only download or cross-compile run on the build platform
# (--platform=$BUILDPLATFORM), so they run natively instead of under QEMU.

ARG ALMALINUX_IMAGE=almalinux:9

# Bump to pick up a change to the Argo CI helper scripts copied in near the end.
ARG CI_SCRIPTS_VERSION=v2
FROM calico/ci-scripts:${CI_SCRIPTS_VERSION} AS ci-scripts

################################################################################
# Base: AlmaLinux and the general system packages.
################################################################################
FROM ${ALMALINUX_IMAGE} AS base

# General packages, including the dependencies of the dnf-installed components
# below that are not specific to them (the C toolchain, rpm macros, SELinux
# tools, ...). Those then come from this layer, so the component layers only
# carry their own files and run no scriptlets for shared packages.
RUN set -eux; \
    dnf upgrade -y; \
    dnf install -y epel-release; \
    dnf --enablerepo=crb install -y \
        autoconf \
        automake \
        binutils \
        bpftool \
        bsdtar \
        ccache \
        cpio \
        diffutils \
        elfutils-libelf-devel \
        environment-modules \
        file \
        gcc \
        gcc-c++ \
        git \
        glibc-gconv-extra \
        iproute-devel \
        iproute-tc \
        iputils \
        jq \
        libatomic \
        libbpf-devel \
        libcurl-devel \
        libpcap-devel \
        libstdc++-devel \
        libtool \
        make \
        man-db \
        openssh-clients \
        patch \
        pcre-devel \
        pigz \
        pkg-config \
        policycoreutils-python-utils \
        procps-ng \
        python3 \
        redhat-rpm-config \
        scl-utils \
        sudo \
        wget \
        xz \
        yq \
        zip; \
    # Do not create mail box.
    sed -i 's/^CREATE_MAIL_SPOOL=yes/CREATE_MAIL_SPOOL=no/' /etc/default/useradd; \
    dnf clean all; \
    rm -rf /var/cache/dnf /var/log/dnf* /var/log/hawkey.log

################################################################################
# Fetcher: tools for the stages that only download or cross-compile. Runs on the
# build platform and is independent of the base, so a base rebuild does not
# rebuild those stages.
################################################################################
FROM --platform=$BUILDPLATFORM ${ALMALINUX_IMAGE} AS fetcher

RUN set -eux; \
    dnf install -y bsdtar cpio dnf-plugins-core patch; \
    dnf clean all

################################################################################
# Components installed from RPMs. These run on the target platform on top of
# the base so that their dependencies resolve against it; only the files of the
# packages they add end up in /out.
################################################################################
FROM base AS llvm
ARG LLVM_VERSION
RUN --mount=type=bind,source=scripts/dnf-install-export.sh,target=/tmp/dnf-install-export.sh \
    set -eux; \
    : "${LLVM_VERSION:?LLVM_VERSION build arg is required}"; \
    bash /tmp/dnf-install-export.sh /out --enablerepo=crb \
        clang-${LLVM_VERSION} \
        lld-${LLVM_VERSION} \
        llvm-${LLVM_VERSION}

# mingw is used to cross-compile Windows binaries (amd64 only).
FROM base AS mingw
ARG TARGETARCH
RUN --mount=type=bind,source=scripts/dnf-install-export.sh,target=/tmp/dnf-install-export.sh \
    set -eux; \
    mkdir -p /out; \
    if [ "${TARGETARCH}" = "amd64" ]; then \
        bash /tmp/dnf-install-export.sh /out --enablerepo=crb mingw64-gcc; \
    fi

# Google Cloud SDK for GCR/GAR (amd64 and arm64 only).
# See https://cloud.google.com/sdk/docs/install#rpm for installation details
FROM base AS gcloud
ARG TARGETARCH
COPY google/google-cloud-sdk.repo /etc/yum.repos.d/google-cloud-sdk.repo
# The package's post-install step compiles the SDK's Python files, which no
# package owns, so the whole SDK directory is exported. SOURCE_DATE_EPOCH makes
# Python write hash-based .pyc files (no build timestamp inside) and the export
# script pin their mtimes; PYTHONHASHSEED fixes the order of sets in them. With
# both, a rebuild of this stage gives the same layer.
RUN --mount=type=bind,source=scripts/dnf-install-export.sh,target=/tmp/dnf-install-export.sh \
    set -eux; \
    mkdir -p /out/etc/yum.repos.d; \
    cp /etc/yum.repos.d/google-cloud-sdk.repo /out/etc/yum.repos.d/; \
    if [ "${TARGETARCH}" = "amd64" ] || [ "${TARGETARCH}" = "arm64" ]; then \
        SOURCE_DATE_EPOCH=0 PYTHONHASHSEED=0 EXTRA_PATHS=/usr/lib64/google-cloud-sdk \
            bash /tmp/dnf-install-export.sh /out --enablerepo=google-cloud-cli \
            google-cloud-cli \
            google-cloud-cli-docker-credential-gcr; \
    fi

# su-exec is used by the entrypoint script to execute the user's command with
# the right UID/GID. It is built with the base's gcc rather than clang, since
# it is part of the go-base image, which has no LLVM.
FROM base AS su-exec
RUN set -eux; \
    mkdir -p /out/usr/bin; \
    curl -sfL https://raw.githubusercontent.com/ncopa/su-exec/master/su-exec.c -o /tmp/su-exec.c; \
    gcc -Wall -O2 /tmp/su-exec.c -o /out/usr/bin/su-exec

################################################################################
# Cross-compilation sysroots for arm64, ppc64le, and s390x (amd64 only).
#
# This enables native-speed Go+CGO cross-compilation instead of QEMU emulation,
# which is ~10-15x faster (e.g. 2-3 min vs 30+ min for calico-node).
#
# Clang is used as the cross-compiler -- it is a native cross-compiler and
# doesn't need per-arch GCC toolchains. We download target-arch RPMs from
# AlmaLinux mirrors and extract them into per-arch sysroot directories.
################################################################################
FROM fetcher AS sysroots
ARG TARGETARCH
RUN set -eux; \
    mkdir -p /out; \
    if [ "${TARGETARCH}" = "amd64" ]; then \
        # Download and extract target-arch C runtime, kernel headers, and
        # libraries needed for CGO cross-linking.
    for arch in aarch64 ppc64le s390x; do \
        case "${arch}" in \
            aarch64)   triple=aarch64-linux-gnu ;; \
            ppc64le)   triple=powerpc64le-linux-gnu ;; \
            s390x)     triple=s390x-linux-gnu ;; \
        esac; \
        sysroot="/out/usr/${triple}/sys-root"; \
        mkdir -p "${sysroot}"; \
        tmpdir=$(mktemp -d); \
        # Base packages for all architectures
        packages="gcc libgcc glibc glibc-devel kernel-headers elfutils-libelf elfutils-libelf-devel libpcap libpcap-devel zlib zlib-devel"; \
        # Add s390x-specific packages
        if [ "${arch}" = "s390x" ]; then \
            packages="${packages} glibc-headers"; \
        fi; \
        dnf download --destdir="${tmpdir}" \
            --repofrompath="alma-${arch}-baseos,https://repo.almalinux.org/almalinux/9/BaseOS/${arch}/os/" \
            --repofrompath="alma-${arch}-appstream,https://repo.almalinux.org/almalinux/9/AppStream/${arch}/os/" \
            --repofrompath="alma-${arch}-crb,https://repo.almalinux.org/almalinux/9/CRB/${arch}/os/" \
            --repo="alma-${arch}-baseos" \
            --repo="alma-${arch}-appstream" \
            --repo="alma-${arch}-crb" \
            --setopt="alma-${arch}-baseos.mirrorlist=https://mirrors.almalinux.org/mirrorlist/9/baseos" \
            --setopt="alma-${arch}-baseos.gpgcheck=1" \
            --setopt="alma-${arch}-baseos.gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-AlmaLinux-9" \
            --setopt="alma-${arch}-appstream.mirrorlist=https://mirrors.almalinux.org/mirrorlist/9/appstream" \
            --setopt="alma-${arch}-appstream.gpgcheck=1" \
            --setopt="alma-${arch}-appstream.gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-AlmaLinux-9" \
            --setopt="alma-${arch}-crb.mirrorlist=https://mirrors.almalinux.org/mirrorlist/9/crb" \
            --setopt="alma-${arch}-crb.gpgcheck=1" \
            --setopt="alma-${arch}-crb.gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-AlmaLinux-9" \
            --forcearch="${arch}" \
            ${packages}; \
        for rpm in "${tmpdir}"/*.rpm; do \
            rpm2cpio "${rpm}" | cpio -idm -D "${sysroot}"; \
        done; \
        rm -rf "${tmpdir}"; \
        # Replicate AlmaLinux's usrmerge layout (/lib64 → usr/lib64) so that
        # absolute paths in glibc's linker scripts resolve under --sysroot.
        for dir in lib lib64; do \
            if [ -d "${sysroot}/${dir}" ] && [ ! -L "${sysroot}/${dir}" ]; then \
                mkdir -p "${sysroot}/usr/${dir}"; \
                cp -a "${sysroot}/${dir}/." "${sysroot}/usr/${dir}/"; \
                rm -rf "${sysroot}/${dir}"; \
            fi; \
            if [ ! -e "${sysroot}/${dir}" ]; then \
                ln -s "usr/${dir}" "${sysroot}/${dir}"; \
            fi; \
        done; \
        # s390x's libgcc package ships libgcc_s.so as an absolute symlink to
        # /lib64/libgcc_s.so.1, which ld.lld follows to the host fs (--sysroot
        # is not applied to symlinks). Replace it with a linker script (what
        # aarch64/ppc64le ship), since ld.lld does apply --sysroot to absolute
        # paths inside linker scripts.
        if [ "${arch}" = "s390x" ]; then \
            for libgcc_s in "${sysroot}"/usr/lib/gcc/s390x-redhat-linux/*/libgcc_s.so; do \
                [ -L "${libgcc_s}" ] || continue; \
                rm "${libgcc_s}"; \
                printf 'OUTPUT_FORMAT(elf64-s390)\nGROUP ( /lib64/libgcc_s.so.1 libgcc.a )\n' > "${libgcc_s}"; \
            done; \
        fi; \
    done; \
    fi

################################################################################
# Go
################################################################################
FROM fetcher AS golang
ARG TARGETARCH
ARG GOLANG_VERSION
ARG GOLANG_SHA256_AMD64
ARG GOLANG_SHA256_ARM64
ARG GOLANG_SHA256_PPC64LE
ARG GOLANG_SHA256_S390X
RUN --mount=type=bind,source=scripts/install-go.sh,target=/tmp/install-go.sh \
    bash /tmp/install-go.sh "${TARGETARCH}" /out/usr/local

# Go for the build platform, used to cross-compile the Go utilities below.
FROM fetcher AS golang-host
ARG BUILDARCH
ARG GOLANG_VERSION
ARG GOLANG_SHA256_AMD64
ARG GOLANG_SHA256_ARM64
ARG GOLANG_SHA256_PPC64LE
ARG GOLANG_SHA256_S390X
RUN --mount=type=bind,source=scripts/install-go.sh,target=/tmp/install-go.sh \
    bash /tmp/install-go.sh "${BUILDARCH}" /usr/local
ENV PATH=/usr/local/go/bin:$PATH
ENV GOTOOLCHAIN=local
ENV CGO_ENABLED=0
ENV GOCACHE=/root/.cache/go-build
ENV GOMODCACHE=/root/.cache/go-mod

################################################################################
# Go utilities, cross-compiled on the build platform.
################################################################################

# Utilities installed with "go install" into $GOPATH/bin.
FROM golang-host AS go-tools
ARG TARGETARCH
ARG KUBERNETES_VERSION
ARG GINKGO_VERSION=v2.35.0
RUN --mount=type=cache,target=/root/.cache \
    set -eux; \
    : "${KUBERNETES_VERSION:?KUBERNETES_VERSION build arg is required}"; \
    k8s_libs_version=$(echo "${KUBERNETES_VERSION}" | sed 's/^1/0/'); \
    export GOPATH=/tmp/gopath GOOS=linux GOARCH=${TARGETARCH}; \
    go install github.com/jstemmer/go-junit-report@v1.0.0; \
    go install github.com/onsi/ginkgo/v2/ginkgo@${GINKGO_VERSION}; \
    go install github.com/wadey/gocovmerge@v0.0.0-20160331181800-b5bfa59ec0ad; \
    go install golang.org/x/tools/cmd/goimports@v0.53.0; \
    go install golang.org/x/tools/cmd/stringer@v0.53.0; \
    go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.2; \
    go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.12; \
    go install gotest.tools/gotestsum@v1.13.0; \
    go install k8s.io/code-generator/cmd/applyconfiguration-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/client-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/conversion-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/deepcopy-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/defaulter-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/informer-gen@v${k8s_libs_version}; \
    go install k8s.io/code-generator/cmd/lister-gen@v${k8s_libs_version}; \
    go install k8s.io/kube-openapi/cmd/openapi-gen@v0.0.0-20260721132016-d427ff9ee9ad; \
    go install mvdan.cc/gofumpt@v0.12.0; \
    # go install puts cross-compiled binaries in bin/<GOOS>_<GOARCH>.
    mkdir -p /out/go/bin /out/go/src; \
    if [ -d "${GOPATH}/bin/linux_${TARGETARCH}" ]; then \
        mv "${GOPATH}/bin/linux_${TARGETARCH}"/* /out/go/bin/; \
    else \
        mv "${GOPATH}/bin"/* /out/go/bin/; \
    fi; \
    # Everything under the GOPATH is writable by everyone.
    chmod -R 777 /out/go

# controller-gen is used for generating CRD files.
FROM golang-host AS controller-gen
ARG TARGETARCH
ARG CONTROLLER_TOOLS_VERSION=v0.18.0
COPY patches/controller-gen-Support-Calico-NumOrString-types.patch /tmp/controller-tools/calico.patch
RUN --mount=type=cache,target=/root/.cache \
    set -eux; \
    curl -sfL https://github.com/kubernetes-sigs/controller-tools/archive/refs/tags/${CONTROLLER_TOOLS_VERSION}.tar.gz | tar xz --strip-components 1 -C /tmp/controller-tools; \
    cd /tmp/controller-tools; \
    patch -p1 < calico.patch; \
    GOOS=linux GOARCH=${TARGETARCH} go build -o /out/usr/local/bin/controller-gen -v -buildvcs=false \
        -ldflags "-X sigs.k8s.io/controller-tools/pkg/version.version=${CONTROLLER_TOOLS_VERSION} -s -w" ./cmd/controller-gen

################################################################################
# Prebuilt release binaries, downloaded on the build platform. One stage (and
# so one layer) per tool, so bumping one tool only changes its own layer.
################################################################################

# Protocol Buffers compiler
FROM fetcher AS protoc
ARG TARGETARCH
ARG PROTOC_VERSION=36.2
RUN set -eux; \
    case "${TARGETARCH}" in \
    'amd64') arch=x86_64 ;; \
    'arm64') arch=aarch_64 ;; \
    'ppc64le') arch=ppcle_64 ;; \
    's390x') arch=s390_64 ;; \
    *) echo >&2 "error: unsupported architecture '${TARGETARCH}'"; exit 1 ;; \
    esac; \
    mkdir -p /out/usr; \
    curl -sfL "https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-${arch}.zip" | bsdtar -xf - -C /out/usr; \
    chmod +x /out/usr/bin/protoc; \
    rm -f /out/usr/readme.txt

# kube-apiserver, kube-controller-manager and kubectl, used in tests.
FROM fetcher AS kubernetes
ARG TARGETARCH
ARG KUBERNETES_VERSION
RUN set -eux; \
    : "${KUBERNETES_VERSION:?KUBERNETES_VERSION build arg is required}"; \
    mkdir -p /out/usr/local/bin; \
    cd /out/usr/local/bin; \
    curl -sfL https://dl.k8s.io/v${KUBERNETES_VERSION}/bin/linux/${TARGETARCH}/kube-apiserver -o kube-apiserver; \
    curl -sfL https://dl.k8s.io/release/v${KUBERNETES_VERSION}/bin/linux/${TARGETARCH}/kubectl -o kubectl; \
    curl -sfL https://dl.k8s.io/v${KUBERNETES_VERSION}/bin/linux/${TARGETARCH}/kube-controller-manager -o kube-controller-manager; \
    chmod +x kube-apiserver kubectl kube-controller-manager

# crane is needed for our release targets to copy images from the dev
# registries to the release registries (amd64 only).
FROM fetcher AS crane
ARG TARGETARCH
ARG CONTAINERREGISTRY_VERSION=v0.22.1
RUN set -eux; \
    mkdir -p /out/usr/local/bin; \
    if [ "${TARGETARCH}" = "amd64" ]; then \
        curl -sfL https://github.com/google/go-containerregistry/releases/download/${CONTAINERREGISTRY_VERSION}/go-containerregistry_Linux_x86_64.tar.gz | tar xz --no-same-owner -C /out/usr/local/bin crane; \
    fi

FROM fetcher AS golangci-lint
ARG TARGETARCH
ARG GO_LINT_VERSION=v2.15.0
RUN set -eux; \
    v=${GO_LINT_VERSION#v}; \
    name=golangci-lint-${v}-linux-${TARGETARCH}; \
    base_url=https://github.com/golangci/golangci-lint/releases/download/${GO_LINT_VERSION}; \
    cd /tmp; \
    curl -sfLO ${base_url}/${name}.tar.gz; \
    curl -sfL ${base_url}/golangci-lint-${v}-checksums.txt | grep " ${name}.tar.gz$" | sha256sum -c -; \
    mkdir -p /out/usr/local/bin; \
    tar xzf ${name}.tar.gz --no-same-owner --strip-components 1 -C /out/usr/local/bin ${name}/golangci-lint; \
    rm -f ${name}.tar.gz

# OpenTelemetry Collector Builder for otel-collector (amd64 and arm64 only).
FROM fetcher AS ocb
ARG TARGETARCH
ARG OCB_VERSION=0.157.0
RUN set -eux; \
    mkdir -p /out/usr/local/bin; \
    if [ "${TARGETARCH}" = "amd64" ] || [ "${TARGETARCH}" = "arm64" ]; then \
        curl -sfL https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/cmd%2Fbuilder%2Fv${OCB_VERSION}/ocb_${OCB_VERSION}_linux_${TARGETARCH} -o /out/usr/local/bin/ocb; \
        chmod +x /out/usr/local/bin/ocb; \
    fi

# mockery (amd64 and arm64 only).
FROM fetcher AS mockery
ARG TARGETARCH
ARG MOCKERY_VERSION=3.9.2
RUN set -eux; \
    mkdir -p /out/usr/local/bin; \
    case "${TARGETARCH}" in \
    'amd64') arch=x86_64 ;; \
    'arm64') arch=arm64 ;; \
    *) echo >&2 "warning: unsupported architecture '${TARGETARCH}'"; exit 0 ;; \
    esac; \
    curl -sfL https://github.com/vektra/mockery/releases/download/v${MOCKERY_VERSION}/mockery_${MOCKERY_VERSION}_Linux_${arch}.tar.gz | tar xz --no-same-owner -C /out/usr/local/bin mockery

# Argo CI helper scripts, so this image can serve as the base for Argo
# workflows, which have no pre-checkout step. Semaphore runners do their own
# checkout and ignore these.
FROM fetcher AS ci-scripts-out
COPY --from=ci-scripts /artifact /changesIn /checkout /createLocalSecret /logSection /setupGithubSSH /out/usr/local/bin/
# Some callers use the kebab-case spellings; alias them so there is one
# implementation rather than two that can disagree.
RUN set -eux; \
    cd /out/usr/local/bin; \
    ln -sf setupGithubSSH setup-github-ssh; \
    ln -sf createLocalSecret create-local-secret

# The image's GOPATH. Everything under it is writable by everyone.
FROM fetcher AS gopath
RUN set -eux; \
    mkdir -p /out/go/bin /out/go/src; \
    chmod -R 777 /out/go

################################################################################
# go-base: published as calico/go-build:<Go version> (e.g. 1.27.5). The base
# plus Go and the entrypoint, without LLVM, Kubernetes or the other tools, so it
# is smaller and quicker to pull. cgo builds use the base's gcc.
#
# It is also the bottom of the full image below, so the full image's first
# layers are this image's layers, and a host that has pulled one only pulls the
# difference to get the other.
################################################################################
FROM base AS go-base

ENV GOPATH=/go
ENV GOTOOLCHAIN=local
ENV PATH=$GOPATH/bin:/usr/local/go/bin:$PATH

COPY --link --from=su-exec /out/ /
COPY --link --from=gopath /out/ /
COPY --link --from=golang /out/ /
COPY --link entrypoint.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

################################################################################
# Final image, published as calico/go-build:<Go>-llvm<LLVM>-k8s<Kubernetes>:
# go-base plus one --link layer per component, roughly from the least to the
# most frequently changed.
################################################################################
FROM go-base

ARG TARGETARCH

ENV CC=clang
ENV CXX=clang++

COPY --link --from=sysroots /out/ /
COPY --link --from=mingw /out/ /
COPY --link --from=gcloud /out/ /
COPY --link --from=llvm /out/ /
COPY --link --from=go-tools /out/ /
COPY --link --from=controller-gen /out/ /
COPY --link --from=protoc /out/ /
COPY --link --from=kubernetes /out/ /
COPY --link --from=crane /out/ /
COPY --link --from=golangci-lint /out/ /
COPY --link --from=ocb /out/ /
COPY --link --from=mockery /out/ /
COPY --link --from=ci-scripts-out /out/ /

# Allow validated remote servers
COPY --link ssh_known_hosts /etc/ssh/ssh_known_hosts

# Copy semvalidator release tool.
COPY --link bin/semvalidator-${TARGETARCH} /usr/local/bin/semvalidator

# The CI VM lifecycle tool, for steps that drive a VM from a go-build container.
COPY --link bin/scratch-utils-${TARGETARCH} /usr/local/bin/scratch-utils

# A GOCACHEPROG helper, so a CI step can read a Go build cache another step left
# on a shared read-only disk in place, instead of unpacking a copy.
COPY --link bin/gocacheprog-${TARGETARCH} /usr/local/bin/gocacheprog

COPY --link versions.yaml /etc/versions.yaml
