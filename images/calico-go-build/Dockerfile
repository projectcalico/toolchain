ARG TARGETARCH=${TARGETARCH}

# Bump to pick up a change to the Argo CI helper scripts copied in near the end.
ARG CI_SCRIPTS_VERSION=v2
FROM calico/ci-scripts:${CI_SCRIPTS_VERSION} AS ci-scripts

FROM almalinux:9 AS builder

ARG TARGETARCH

ARG CONTAINERREGISTRY_VERSION=v0.22.1
ARG CONTROLLER_TOOLS_VERSION=v0.18.0
ARG GINKGO_VERSION=v2.35.0
ARG GO_LINT_VERSION=v2.15.0
ARG MOCKERY_VERSION=3.9.2
ARG OCB_VERSION=0.157.0
ARG PROTOC_VERSION=36.2
ARG PRETTIER_VERSION=3.6.2

ENV PATH=/usr/local/go/bin:$PATH
ENV CC=clang
ENV CXX=clang++

# Install system dependencies
COPY versions.yaml /etc/versions.yaml

RUN dnf upgrade -y && dnf install -y epel-release && \
    dnf install -y yq

RUN set -eux; \
    llvm_version=$(yq -r .llvm.version /etc/versions.yaml); \
    dnf --enablerepo=crb install -y \
        autoconf \
        automake \
        bpftool \
        bsdtar \
        ccache \
        clang-${llvm_version} \
        cpio \
        elfutils-libelf-devel \
        git \
        iproute-devel \
        iproute-tc \
        iputils \
        jq \
        libbpf-devel \
        libcurl-devel \
        libpcap-devel \
        libtool \
        lld-${llvm_version} \
        llvm-${llvm_version} \
        make \
        openssh-clients \
        patch \
        pcre-devel \
        pigz \
        pkg-config \
        sudo \
        wget \
        xz \
        zip

# Install cross-compilation sysroots for arm64, ppc64le, and s390x (amd64 only).
# This enables native-speed Go+CGO cross-compilation instead of QEMU emulation,
# which is ~10-15x faster (e.g. 2-3 min vs 30+ min for calico-node).
#
# Clang (already installed above) is used as the cross-compiler — it is a native
# cross-compiler and doesn't need per-arch GCC toolchains.  We download target-arch
# RPMs from AlmaLinux mirrors and extract them into per-arch sysroot directories.
RUN set -eux; \
    if [ "${TARGETARCH}" = "amd64" ]; then \
        dnf --enablerepo=crb install -y \
            mingw64-gcc; \
        # Download and extract target-arch C runtime, kernel headers, and
        # libraries needed for CGO cross-linking.
        for arch in aarch64 ppc64le s390x; do \
            case "${arch}" in \
                aarch64)   triple=aarch64-linux-gnu ;; \
                ppc64le)   triple=powerpc64le-linux-gnu ;; \
                s390x)     triple=s390x-linux-gnu ;; \
            esac; \
            sysroot="/usr/${triple}/sys-root"; \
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

# Install Google Cloud SDK for GCR/GAR
# See https://cloud.google.com/sdk/docs/install#rpm for installation details
COPY google/google-cloud-sdk.repo /etc/yum.repos.d/google-cloud-sdk.repo

RUN set -eux; \
    if [ "${TARGETARCH}" = "amd64" ] || [ "${TARGETARCH}" = "arm64" ]; then \
        dnf --enablerepo=google-cloud-cli install -y \
            google-cloud-cli \
            google-cloud-cli-docker-credential-gcr; \
    fi

# Formats generated YAML (CRDs) in place of a separate prettier container.
RUN set -eux; \
    dnf module enable -y nodejs:22; \
    dnf install -y nodejs npm; \
    npm install -g --no-fund --no-audit prettier@${PRETTIER_VERSION}; \
    npm cache clean --force

RUN dnf clean all

# Install Go official release
RUN set -eux; \
    golang_version=$(yq -r .golang.version /etc/versions.yaml); \
    golang_checksum=$(yq -r .golang.checksum.sha256.${TARGETARCH} /etc/versions.yaml); \
    url=; \
    case "${TARGETARCH}" in \
    'amd64') \
        url="https://dl.google.com/go/go${golang_version}.linux-amd64.tar.gz"; \
        sha256="${golang_checksum}"; \
        ;; \
    'arm64') \
        url="https://dl.google.com/go/go${golang_version}.linux-arm64.tar.gz"; \
        sha256="${golang_checksum}"; \
        ;; \
    'ppc64le') \
        url="https://dl.google.com/go/go${golang_version}.linux-ppc64le.tar.gz"; \
        sha256="${golang_checksum}"; \
        ;; \
    's390x') \
        url="https://dl.google.com/go/go${golang_version}.linux-s390x.tar.gz"; \
        sha256="${golang_checksum}"; \
        ;; \
    *) echo >&2 "error: unsupported architecture '${TARGETARCH}'"; exit 1 ;; \
    esac; \
    \
    wget -O go.tgz.asc "$url.asc"; \
    wget -O go.tgz "$url" --progress=dot:giga; \
    echo "$sha256 *go.tgz" | sha256sum -c -; \
    \
    # https://github.com/golang/go/issues/14739#issuecomment-324767697
    GNUPGHOME="$(mktemp -d)"; export GNUPGHOME; \
    # https://www.google.com/linuxrepositories/
    gpg --batch --keyserver keyserver.ubuntu.com --recv-keys 'EB4C 1BFD 4F04 2F6D DDCC  EC91 7721 F63B D38B 4796'; \
    # let's also fetch the specific subkey of that key explicitly that we expect "go.tgz.asc" to be signed by, just to make sure we definitely have it
    gpg --batch --keyserver keyserver.ubuntu.com --recv-keys '2F52 8D36 D67B 69ED F998  D857 78BD 6547 3CB3 BD13'; \
    gpg --batch --verify go.tgz.asc go.tgz; \
    gpgconf --kill all; \
    rm -rf "$GNUPGHOME" go.tgz.asc; \
    \
    tar -C /usr/local -xzf go.tgz; \
    rm -f go.tgz*; \
    \
    go version

# don't auto-upgrade the gotoolchain
# https://github.com/docker-library/golang/issues/472
ENV GOTOOLCHAIN=local

ENV GOPATH=/go
ENV PATH=$GOPATH/bin:$PATH
RUN mkdir -p "$GOPATH/src" "$GOPATH/bin" && chmod -R 1777 "$GOPATH"

# su-exec is used by the entrypoint script to execute the user's command with the right UID/GID.
RUN set -eux; \
    curl -sfL https://raw.githubusercontent.com/ncopa/su-exec/master/su-exec.c -o /tmp/su-exec.c; \
    clang -Wall -O2 /tmp/su-exec.c -o /usr/bin/su-exec; \
    rm -f /tmp/su-exec.c

# Install Protocol Buffers compiler
RUN set -eux; \
    case "${TARGETARCH}" in \
    'amd64') \
        url="https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-x86_64.zip"; \
        ;; \
    'arm64') \
        url="https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-aarch_64.zip"; \
        ;; \
    'ppc64le') \
        url="https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-ppcle_64.zip"; \
        ;; \
    's390x') \
        url="https://github.com/protocolbuffers/protobuf/releases/download/v${PROTOC_VERSION}/protoc-${PROTOC_VERSION}-linux-s390_64.zip"; \
        ;; \
    *) echo >&2 "error: unsupported architecture '${TARGETARCH}'"; exit 1 ;; \
    esac; \
    \
    curl -sfL "$url" | bsdtar -xf - -C /usr && chmod +x /usr/bin/protoc; \
    \
    protoc --version

# Install Go utilities

# controller-gen is used for generating CRD files.
COPY patches/controller-gen-Support-Calico-NumOrString-types.patch /tmp/controller-tools/calico.patch

RUN set -eux; \
    curl -sfL https://github.com/kubernetes-sigs/controller-tools/archive/refs/tags/${CONTROLLER_TOOLS_VERSION}.tar.gz | tar xz --strip-components 1 -C /tmp/controller-tools; \
    cd /tmp/controller-tools && patch -p1 < calico.patch && CGO_ENABLED=0 go build -o /usr/local/bin/controller-gen -v -buildvcs=false \
        -ldflags "-X sigs.k8s.io/controller-tools/pkg/version.version=${CONTROLLER_TOOLS_VERSION} -s -w" ./cmd/controller-gen; \
    rm -fr /tmp/controller-tools

# crane is needed for our release targets to copy images from the dev registries to the release registries.
RUN set -eux; \
    if [ "${TARGETARCH}" = "amd64" ]; then \
        curl -sfL https://github.com/google/go-containerregistry/releases/download/${CONTAINERREGISTRY_VERSION}/go-containerregistry_Linux_x86_64.tar.gz | tar xz -C /usr/local/bin crane; \
    fi

RUN curl -sSfL https://golangci-lint.run/install.sh | sh -s -- -b /usr/local/bin ${GO_LINT_VERSION}

# Install necessary Kubernetes binaries used in tests.
RUN set -eux; \
    k8s_version=$(yq -r .kubernetes.version /etc/versions.yaml); \
    curl -sfL https://dl.k8s.io/v${k8s_version}/bin/linux/${TARGETARCH}/kube-apiserver -o /usr/local/bin/kube-apiserver && chmod +x /usr/local/bin/kube-apiserver && \
    curl -sfL https://dl.k8s.io/release/v${k8s_version}/bin/linux/${TARGETARCH}/kubectl -o /usr/local/bin/kubectl && chmod +x /usr/local/bin/kubectl && \
    curl -sfL https://dl.k8s.io/v${k8s_version}/bin/linux/${TARGETARCH}/kube-controller-manager -o /usr/local/bin/kube-controller-manager && chmod +x /usr/local/bin/kube-controller-manager

# Install OpenTelemetry Collector Builder for otel-collector.
RUN set -eux; \
    if [ "${TARGETARCH}" = "amd64" ] || [ "${TARGETARCH}" = "arm64" ]; then \
        curl -sfL https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/cmd%2Fbuilder%2Fv${OCB_VERSION}/ocb_${OCB_VERSION}_linux_${TARGETARCH} -o /usr/local/bin/ocb && chmod +x /usr/local/bin/ocb; \
    fi

RUN set -eux; \
    case "${TARGETARCH}" in \
    'amd64') \
        curl -sfL https://github.com/vektra/mockery/releases/download/v${MOCKERY_VERSION}/mockery_${MOCKERY_VERSION}_Linux_x86_64.tar.gz | tar xz -C /usr/local/bin --extract mockery; \
        ;; \
    'arm64') \
        curl -sfL https://github.com/vektra/mockery/releases/download/v${MOCKERY_VERSION}/mockery_${MOCKERY_VERSION}_Linux_arm64.tar.gz | tar xz -C /usr/local/bin --extract mockery; \
        ;; \
    *) echo >&2 "warning: unsupported architecture '${TARGETARCH}'" ;; \
    esac

# Install go programs that we rely on
RUN set -eux; \
    k8s_libs_version=$(yq -r .kubernetes.version /etc/versions.yaml | sed 's/^1/0/'); \
    go install github.com/jstemmer/go-junit-report@v1.0.0 && \
    go install github.com/onsi/ginkgo/v2/ginkgo@${GINKGO_VERSION} && \
    go install github.com/wadey/gocovmerge@v0.0.0-20160331181800-b5bfa59ec0ad && \
    go install golang.org/x/tools/cmd/goimports@v0.53.0 && \
    go install golang.org/x/tools/cmd/stringer@v0.53.0 && \
    go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.2 && \
    go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.12 && \
    go install gotest.tools/gotestsum@v1.13.0 && \
    go install k8s.io/code-generator/cmd/applyconfiguration-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/client-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/conversion-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/deepcopy-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/defaulter-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/informer-gen@v${k8s_libs_version} && \
    go install k8s.io/code-generator/cmd/lister-gen@v${k8s_libs_version} && \
    go install k8s.io/kube-openapi/cmd/openapi-gen@v0.0.0-20260721132016-d427ff9ee9ad && \
    go install mvdan.cc/gofumpt@v0.12.0

# Cleanup module cache after we have built and installed all Go utilities
RUN go clean -modcache && go clean -cache

# Ensure that everything under the GOPATH is writable by everyone
RUN chmod -R 777 $GOPATH

# Do not create mail box.
RUN sed -i 's/^CREATE_MAIL_SPOOL=yes/CREATE_MAIL_SPOOL=no/' /etc/default/useradd

# Allow validated remote servers
COPY ssh_known_hosts /etc/ssh/ssh_known_hosts

# Copy semvalidator release tool.
COPY bin/semvalidator-${TARGETARCH} /usr/local/bin/semvalidator

# The CI VM lifecycle tool, for steps that drive a VM from a go-build container.
COPY bin/scratch-utils-${TARGETARCH} /usr/local/bin/scratch-utils

# A GOCACHEPROG helper, so a CI step can read a Go build cache another step left
# on a shared read-only disk in place, instead of unpacking a copy.
COPY bin/gocacheprog-${TARGETARCH} /usr/local/bin/gocacheprog

# Install Argo CI helper scripts so this image can serve as the base for Argo
# workflows, which have no pre-checkout step. Semaphore runners do their own
# checkout and ignore these.
COPY --from=ci-scripts /artifact /usr/local/bin/artifact
COPY --from=ci-scripts /changesIn /usr/local/bin/changesIn
COPY --from=ci-scripts /checkout /usr/local/bin/checkout
COPY --from=ci-scripts /createLocalSecret /usr/local/bin/createLocalSecret
COPY --from=ci-scripts /logSection /usr/local/bin/logSection
COPY --from=ci-scripts /setupGithubSSH /usr/local/bin/setupGithubSSH

# Some callers use the kebab-case spellings; alias them so there is one
# implementation rather than two that can disagree.
RUN set -eux; \
    cd /usr/local/bin; \
    ln -sf setupGithubSSH setup-github-ssh; \
    ln -sf createLocalSecret create-local-secret

COPY entrypoint.sh /usr/local/bin/entrypoint.sh

# Squash into a single layer
FROM scratch

ENV GOPATH=/go
ENV GOTOOLCHAIN=local
ENV CC=clang
ENV CXX=clang++
ENV PATH=$GOPATH/bin:/usr/local/go/bin:$PATH

COPY --from=builder / /

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
