ARG TARGETARCH=${TARGETARCH}

FROM almalinux:10 AS builder

ARG TARGETARCH

# calico/tinygo ships amd64 + arm64 only — TinyGo upstream does not publish
# Linux ppc64le/s390x tarballs. Wasm output is architecture-agnostic (Envoy
# V8 JITs for the host arch at load time), but providing a native arm64
# image lets developers on arm64 Linux hosts build without qemu emulation.
RUN if [ "${TARGETARCH}" != "amd64" ] && [ "${TARGETARCH}" != "arm64" ]; then \
        echo >&2 "error: calico/tinygo: TinyGo upstream does not publish a Linux ${TARGETARCH} tarball"; \
        exit 1; \
    fi

RUN dnf upgrade -y && dnf install -y epel-release && \
    dnf install -y yq

RUN dnf install -y \
        bsdtar \
        file \
        git \
        libstdc++ \
        make \
        wget && \
    dnf clean all

COPY versions.yaml /etc/versions.yaml

# TinyGo internally invokes the host `go` toolchain to compile Go packages
# (parse, type-check, run mod resolution) before lowering through LLVM IR
# to wasm; the bundled `go` is therefore not optional. Pin both versions
# in versions.yaml so the toolchain image is reproducible.
RUN set -eux; \
    golang_version=$(yq -r .golang.version /etc/versions.yaml); \
    golang_sha256=$(yq -r ".golang.checksum.sha256.${TARGETARCH}" /etc/versions.yaml); \
    wget -q -O /tmp/go.tar.gz "https://dl.google.com/go/go${golang_version}.linux-${TARGETARCH}.tar.gz"; \
    echo "${golang_sha256}  /tmp/go.tar.gz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/go.tar.gz; \
    rm /tmp/go.tar.gz

# The amd64 tarball is statically linked. The arm64 one links glibc and
# libstdc++ dynamically and needs GLIBCXX_3.4.30, which rules out AlmaLinux 9.
RUN set -eux; \
    tinygo_version=$(yq -r .tinygo.version /etc/versions.yaml); \
    tinygo_sha256=$(yq -r ".tinygo.checksum.sha256.${TARGETARCH}" /etc/versions.yaml); \
    wget -q -O /tmp/tinygo.tar.gz \
        "https://github.com/tinygo-org/tinygo/releases/download/v${tinygo_version}/tinygo${tinygo_version}.linux-${TARGETARCH}.tar.gz"; \
    echo "${tinygo_sha256}  /tmp/tinygo.tar.gz" | sha256sum -c -; \
    tar -C /usr/local -xzf /tmp/tinygo.tar.gz; \
    rm /tmp/tinygo.tar.gz

# TinyGo builds its own wasi-libc from a fixed source list that leaves out
# musl's ctype functions (toupper, isdigit_l, ...). Go code never calls them,
# but prebuilt C and C++ archives do: wasilibs/go-re2 and wasilibs/nottinygc
# fail to link without them. TinyGo ships the same sources for its Linux
# musl targets, so compile those into every wasip1 build; the linker drops
# the ones a build does not use.
RUN set -eux; \
    cd /usr/local/tinygo; \
    wasi_musl=lib/wasi-libc/libc-top-half/musl; \
    ctype_files=$(ls lib/musl/src/ctype/*.c | sort | yq -o=json -I=0 'split(" ")' -); \
    test "$(echo "${ctype_files}" | yq 'length' -)" -gt 0; \
    wasi_musl="${wasi_musl}" ctype_files="${ctype_files}" yq -i -o=json \
        '.cflags += ["-I{root}/" + strenv(wasi_musl) + "/src/internal", "-I{root}/" + strenv(wasi_musl) + "/src/include", "-I{root}/" + strenv(wasi_musl) + "/arch/wasm32", "-I{root}/" + strenv(wasi_musl) + "/arch/generic"] | .["extra-files"] += (strenv(ctype_files) | from_json)' \
        targets/wasip1.json

ENV GOPATH=/go
ENV PATH=/usr/local/go/bin:/usr/local/tinygo/bin:$PATH

RUN mkdir -p "$GOPATH/src" "$GOPATH/bin" && chmod -R 1777 "$GOPATH"

# Recorded for build-log auditability.
RUN go version && tinygo version

FROM scratch

ENV GOPATH=/go
ENV PATH=/usr/local/go/bin:/usr/local/tinygo/bin:/go/bin:$PATH

COPY --from=builder / /

WORKDIR /go
