include ../lib.Makefile
include ../Makefile.common

CALICO_BASE ?= base
CALICO_BINFMT ?= binfmt
CALICO_GO_BUILD ?= go-build
CALICO_RUST_BUILD ?= rust-build
CALICO_TINYGO ?= tinygo
CALICO_SCRATCH_UTILS ?= scratch-utils
CALICO_SIGNING_TOOLS ?= signing-tools

.PHONY: build
build:
	$(MAKE) -C ../cmd build
	mkdir -p calico-binfmt/bin calico-go-build/bin/
	cp ../cmd/bin/binfmt-$(ARCH) calico-binfmt/bin/binfmt-$(ARCH)
	cp ../cmd/bin/semvalidator-$(ARCH) calico-go-build/bin/semvalidator-$(ARCH)
	cp ../cmd/bin/gocacheprog-$(ARCH) calico-go-build/bin/gocacheprog-$(ARCH)

# Separate so the binfmt image does not compile the GCP SDK to build a binary it
# never contains. go-build ships it too, so a CI step that already runs in go-build
# can drive a VM without a scratch-utils container of its own.
.PHONY: scratch-utils-build
scratch-utils-build:
	$(MAKE) -C ../cmd scratch-utils-build
	mkdir -p calico-scratch-utils/bin/ calico-go-build/bin/
	cp ../cmd/bin/scratch-utils-$(ARCH) calico-scratch-utils/bin/scratch-utils-$(ARCH)
	cp ../cmd/bin/scratch-utils-$(ARCH) calico-go-build/bin/scratch-utils-$(ARCH)

.PHONY: image
image: calico-base-image calico-binfmt-image calico-go-build-image calico-rust-build-image calico-tinygo-image calico-scratch-utils-image calico-signing-tools-image

.PHONY: image-all
image-all: calico-base-image-all calico-binfmt-image calico-go-build-image-all calico-rust-build-image-all calico-tinygo-image-all calico-scratch-utils-image calico-signing-tools-image

################################################################################
# Base image for all Calico components.
################################################################################

# ELF interpreter (dynamic loader) soname
LDSONAME=ld64.so.1
ifeq ($(ARCH),amd64)
	override LDSONAME=ld-linux-x86-64.so.2
else ifeq ($(ARCH),arm64)
	override LDSONAME=ld-linux-aarch64.so.1
else ifeq ($(ARCH),ppc64le)
	override LDSONAME=ld64.so.2
else ifeq ($(ARCH),s390)
	override LDSONAME=ld64.so.1
endif

UBI_VERSIONS ?= ubi9 ubi10

.PHONY: calico-base-image
calico-base-image: $(addprefix calico-base-image-,$(UBI_VERSIONS))

.PHONY: calico-base-image-%
calico-base-image-%: register
	$(DOCKER_BUILD) --build-arg LDSONAME=$(LDSONAME) --build-arg=UBI_VERSION=$* -t $(CALICO_BASE):$*-latest-$(ARCH) -f calico-base/Dockerfile calico-base/
	$(MAKE) BUILD_IMAGES=$(CALICO_BASE) retag-build-images-with-registries VALIDARCHES=$(ARCH) LATEST_IMAGE_TAG=$*-latest IMAGETAG=$*-latest

.PHONY: calico-base-image-all
calico-base-image-all: $(addprefix sub-calico-base-image-,$(VALIDARCHES))
sub-calico-base-image-%:
	$(MAKE) calico-base-image ARCH=$*

.PHONY: calico-base-cd
calico-base-cd: calico-base-image-all var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(foreach version,$(UBI_VERSIONS),$(MAKE) BUILD_IMAGES=$(CALICO_BASE) retag-build-images-with-registries push-images-to-registries push-manifests LATEST_IMAGE_TAG=$(version)-latest IMAGETAG=$(version)-$(BRANCH_NAME) EXCLUDEARCH="$(EXCLUDEARCH)";)

################################################################################
# Calico builder contains Go/Clang compilers and necessary utilities for UT/FVs.
################################################################################

CALICO_GO_BUILD_IMAGETAG ?= latest

# Versions from versions.yaml go in as build args, so each Dockerfile stage only
# depends on the versions it uses (a Go bump does not rebuild the LLVM layer).
GO_BUILD_VERSIONS := calico-go-build/versions.yaml
GO_BUILD_ARGS = \
	--build-arg GOLANG_VERSION=$(shell yq -r '.golang.version' $(GO_BUILD_VERSIONS)) \
	--build-arg GOLANG_SHA256_AMD64=$(shell yq -r '.golang.checksum.sha256.amd64' $(GO_BUILD_VERSIONS)) \
	--build-arg GOLANG_SHA256_ARM64=$(shell yq -r '.golang.checksum.sha256.arm64' $(GO_BUILD_VERSIONS)) \
	--build-arg GOLANG_SHA256_PPC64LE=$(shell yq -r '.golang.checksum.sha256.ppc64le' $(GO_BUILD_VERSIONS)) \
	--build-arg GOLANG_SHA256_S390X=$(shell yq -r '.golang.checksum.sha256.s390x' $(GO_BUILD_VERSIONS)) \
	--build-arg KUBERNETES_VERSION=$(shell yq -r '.kubernetes.version' $(GO_BUILD_VERSIONS)) \
	--build-arg LLVM_VERSION=$(shell yq -r '.llvm.version' $(GO_BUILD_VERSIONS))

# The image is built with one COPY --link layer per component. Reusing those
# layers across builds needs a persistent build cache, and exporting a cache
# needs a docker-container buildx builder (the default "docker" driver can't).
# GO_BUILD_CACHE_FROM/GO_BUILD_CACHE_TO take any --cache-from/--cache-to value,
# e.g. type=registry,ref=...; the default is a local cache directory, one per
# arch since each export replaces the directory's index.
GO_BUILD_CACHE_DIR ?= $(CURDIR)/.buildx-cache/calico-go-build-$(ARCH)
GO_BUILD_CACHE_FROM ?= $(if $(wildcard $(GO_BUILD_CACHE_DIR)/index.json),type=local$(comma)src=$(GO_BUILD_CACHE_DIR))
GO_BUILD_CACHE_TO ?= type=local,dest=$(GO_BUILD_CACHE_DIR),mode=max
GO_BUILD_CACHE_FROM_ARGS = $(if $(GO_BUILD_CACHE_FROM),--cache-from $(GO_BUILD_CACHE_FROM))
GO_BUILD_CACHE_ARGS = $(GO_BUILD_CACHE_FROM_ARGS) $(if $(GO_BUILD_CACHE_TO),--cache-to $(GO_BUILD_CACHE_TO))

# Reproducible layers. A COPY --link layer whose stage only downloads something
# (Go, protoc, kubectl, ...) has the same content on every build, except for the
# timestamps of what the build creates. With SOURCE_DATE_EPOCH set and the
# exporter's rewrite-timestamp=true, every file newer than the epoch gets the
# epoch as its timestamp, so two builds of the same download give byte-identical
# layers, and so the same registry digest, in any image and over any base.
#
# - The epoch is a fixed constant, 2016-05-10T00:00:00Z. A per-commit value
#   (the usual git commit time) would give every commit different digests.
# - Every file in the image's own layers ends up no newer than the epoch, and
#   the image's "created" date is the epoch.
# - The compressed digest depends on the compressor, so the builder's BuildKit
#   version is pinned (a version bump gets a new builder, by name), and images
#   are pushed by BuildKit itself rather than by "docker push", which compresses
#   differently.
# - Provenance and SBOM attestations are off: they turn the pushed per-arch
#   image into an index, which "docker manifest create" cannot amend.
GO_BUILD_SOURCE_DATE_EPOCH := 1462838400
GO_BUILD_BUILDKIT_VERSION ?= v0.35.2
GO_BUILD_BUILDKIT_IMAGE ?= moby/buildkit:$(GO_BUILD_BUILDKIT_VERSION)
GO_BUILD_BUILDER ?= calico-go-build-buildkit-$(GO_BUILD_BUILDKIT_VERSION)
# Extra "docker buildx create" options, e.g. --driver-opt network=host to push
# to a registry on localhost.
GO_BUILD_BUILDER_OPTS ?=

GO_BUILD_DOCKER_BUILD = docker buildx build $(DOCKER_PROGRESS) --platform=linux/$(ARCH) \
	--builder $(GO_BUILD_BUILDER) $(GO_BUILD_ARGS) \
	--build-arg SOURCE_DATE_EPOCH=$(GO_BUILD_SOURCE_DATE_EPOCH) \
	--provenance=false --sbom=false \
	-f calico-go-build/Dockerfile
# Into the local docker image store, like --load.
GO_BUILD_OUTPUT_LOAD = --output type=docker,rewrite-timestamp=true
# Straight to the registry. DRYRUN builds the image but does not push it.
GO_BUILD_OUTPUT_PUSH = --output type=image,push=$(if $(CONFIRM),true,false),rewrite-timestamp=true

.PHONY: calico-go-build-builder
calico-go-build-builder:
	docker buildx inspect $(GO_BUILD_BUILDER) >/dev/null 2>&1 || \
		docker buildx create --name $(GO_BUILD_BUILDER) --driver docker-container \
			--driver-opt image=$(GO_BUILD_BUILDKIT_IMAGE) $(GO_BUILD_BUILDER_OPTS) --bootstrap

# The go-base stage is published on its own as calico/go-build:<Go version>
# (e.g. 1.27.5): Go without LLVM, Kubernetes or the other tools. The full image
# is built FROM it, so its first layers are go-base's. It is built first, from
# the same builder, so the full build reuses its layers from the builder's
# cache. It only reads the exported cache: the full build exports a superset,
# and an export from this build would replace that cache with less.
GO_BUILD_GO_VERSION := $(shell yq -r '.golang.version' $(GO_BUILD_VERSIONS))
GO_BUILD_BASE_LOCAL_TAG := base-latest

.PHONY: calico-go-build-image
calico-go-build-image: register build scratch-utils-build calico-go-build-builder
	$(GO_BUILD_DOCKER_BUILD) $(GO_BUILD_CACHE_FROM_ARGS) $(GO_BUILD_OUTPUT_LOAD) \
		--target go-base -t $(CALICO_GO_BUILD):$(GO_BUILD_BASE_LOCAL_TAG)-$(ARCH) calico-go-build/
	$(GO_BUILD_DOCKER_BUILD) $(GO_BUILD_CACHE_ARGS) $(GO_BUILD_OUTPUT_LOAD) \
		-t $(CALICO_GO_BUILD):latest-$(ARCH) calico-go-build/
	$(MAKE) BUILD_IMAGES=$(CALICO_GO_BUILD) retag-build-images-with-registries VALIDARCHES=$(ARCH) LATEST_IMAGE_TAG=$(GO_BUILD_BASE_LOCAL_TAG) IMAGETAG=base-$(CALICO_GO_BUILD_IMAGETAG)
	$(MAKE) BUILD_IMAGES=$(CALICO_GO_BUILD) retag-build-images-with-registries VALIDARCHES=$(ARCH) IMAGETAG=$(CALICO_GO_BUILD_IMAGETAG)

.PHONY: calico-go-build-image-all
calico-go-build-image-all: $(addprefix sub-calico-go-build-image-,$(VALIDARCHES))
sub-calico-go-build-image-%:
	$(MAKE) calico-go-build-image ARCH=$*

# The tags one ARCH's image is pushed as, for each image tag in $(1): the same
# names retag-build-images-with-registries gives (<tag>-<arch> in every
# registry, plus the bare <tag> for amd64, which the manifest later replaces).
go-build-push-tags = $(foreach registry,$(DEV_REGISTRIES),$(foreach tag,$(1),\
	-t $(call filter-registry,$(registry))$(CALICO_GO_BUILD):$(tag)-$(ARCH) \
	$(if $(filter amd64,$(ARCH)),-t $(registry)/$(CALICO_GO_BUILD):$(tag))))

# A release tag build (BRANCH_NAME is <Go version>-llvm...-k8s...[-N]) pushes
# go-base as :<Go version> first, then the full image. master only pushes the
# full image, so :<Go version> only changes with a release. A re-release (-N)
# tag does push it again.
GO_BUILD_IS_RELEASE = $(filter $(GO_BUILD_GO_VERSION)-%,$(BRANCH_NAME))
GO_BUILD_FULL_TAGS = $(BRANCH_NAME) $(if $(filter master,$(BRANCH_NAME)),latest)

# One ARCH per call (VALIDARCHES=$ARCH in CI). Builds and pushes in one step,
# so the pushed layers are the ones BuildKit compressed.
.PHONY: calico-go-build-cd
calico-go-build-cd: register build scratch-utils-build calico-go-build-builder var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
ifneq ($(GO_BUILD_IS_RELEASE),)
	$(GO_BUILD_DOCKER_BUILD) $(GO_BUILD_CACHE_FROM_ARGS) $(GO_BUILD_OUTPUT_PUSH) \
		--target go-base $(call go-build-push-tags,$(GO_BUILD_GO_VERSION)) calico-go-build/
endif
	$(GO_BUILD_DOCKER_BUILD) $(GO_BUILD_CACHE_ARGS) $(GO_BUILD_OUTPUT_PUSH) \
		$(call go-build-push-tags,$(GO_BUILD_FULL_TAGS)) calico-go-build/

.PHONY: push-calico-go-build-manifests
push-calico-go-build-manifests: var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
ifneq ($(GO_BUILD_IS_RELEASE),)
	$(MAKE) BUILD_IMAGES=$(CALICO_GO_BUILD) push-manifests IMAGETAG=$(GO_BUILD_GO_VERSION) EXCLUDEARCH="$(EXCLUDEARCH)"
endif
	$(MAKE) BUILD_IMAGES=$(CALICO_GO_BUILD) push-manifests IMAGETAG=$(BRANCH_NAME) EXCLUDEARCH="$(EXCLUDEARCH)"
ifeq ($(BRANCH_NAME),master)
	$(MAKE) BUILD_IMAGES=$(CALICO_GO_BUILD) push-manifests IMAGETAG=latest EXCLUDEARCH="$(EXCLUDEARCH)"
endif

################################################################################
# Calico binfmt image provides prebuilt qemu binaries for multi-arch builds.
################################################################################

# qemu-user-static package version from Fedora
QEMU_VERSION ?= $(shell yq -r '.qemu.version' calico-binfmt/versions.yaml)
CALICO_BINFMT_IMAGETAG ?= qemu-v$(QEMU_VERSION)

# We only build for amd64 architecture because our CI/CD runners are x86_64.
.PHONY: calico-binfmt-image
calico-binfmt-image: build
	$(DOCKER_BUILD) --build-arg QEMU_VERSION=$(QEMU_VERSION) -t $(CALICO_BINFMT):$(CALICO_BINFMT_IMAGETAG)-amd64 -f calico-binfmt/Dockerfile calico-binfmt/
	$(MAKE) BUILD_IMAGES=$(CALICO_BINFMT) retag-build-images-with-registries VALIDARCHES=amd64 LATEST_IMAGE_TAG=$(CALICO_BINFMT_IMAGETAG) IMAGETAG=$(CALICO_BINFMT_IMAGETAG)

.PHONY: calico-binfmt-cd
calico-binfmt-cd: calico-binfmt-image var-require-one-of-CONFIRM-DRYRUN
	$(MAKE) BUILD_IMAGES=$(CALICO_BINFMT) retag-build-images-with-registries push-images-to-registries IMAGETAG=$(CALICO_BINFMT_IMAGETAG) LATEST_IMAGE_TAG=$(CALICO_BINFMT_IMAGETAG) VALIDARCHES=amd64 EXCLUDEARCH="$(EXCLUDEARCH)"

################################################################################
# Calico scratch-utils image: the CI VM lifecycle binary.
################################################################################

CALICO_SCRATCH_UTILS_IMAGETAG ?= $(shell yq -r '.scratch-utils.version' calico-scratch-utils/versions.yaml)

# amd64 only, like binfmt: the runners and the GCE VMs are x86_64.
.PHONY: calico-scratch-utils-image
calico-scratch-utils-image: scratch-utils-build
	$(DOCKER_BUILD) -t $(CALICO_SCRATCH_UTILS):$(CALICO_SCRATCH_UTILS_IMAGETAG)-amd64 -f calico-scratch-utils/Dockerfile calico-scratch-utils/
	$(MAKE) BUILD_IMAGES=$(CALICO_SCRATCH_UTILS) retag-build-images-with-registries VALIDARCHES=amd64 LATEST_IMAGE_TAG=$(CALICO_SCRATCH_UTILS_IMAGETAG) IMAGETAG=$(CALICO_SCRATCH_UTILS_IMAGETAG)

# IMAGETAG is the pushed tag, LATEST_IMAGE_TAG the local one built above. A tag
# build pushes the immutable :vX.Y (BRANCH_NAME is the stripped git tag); master
# pushes the moving :master and :latest.
.PHONY: calico-scratch-utils-cd
calico-scratch-utils-cd: calico-scratch-utils-image var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_SCRATCH_UTILS) retag-build-images-with-registries push-images-to-registries IMAGETAG=$(BRANCH_NAME) LATEST_IMAGE_TAG=$(CALICO_SCRATCH_UTILS_IMAGETAG) VALIDARCHES=amd64 EXCLUDEARCH="$(EXCLUDEARCH)"
ifeq ($(BRANCH_NAME),master)
	$(MAKE) BUILD_IMAGES=$(CALICO_SCRATCH_UTILS) retag-build-images-with-registries push-images-to-registries IMAGETAG=latest LATEST_IMAGE_TAG=$(CALICO_SCRATCH_UTILS_IMAGETAG) VALIDARCHES=amd64 EXCLUDEARCH="$(EXCLUDEARCH)"
endif

################################################################################
# Calico signing-tools image: pinned cosign and syft for release signing.
################################################################################

SIGNING_TOOLS_VERSIONS := calico-signing-tools/versions.yaml
CALICO_SIGNING_TOOLS_IMAGETAG ?= $(shell yq -r '.signing-tools.version' $(SIGNING_TOOLS_VERSIONS))

# amd64 only: the release runners are x86_64, and versions.yaml pins amd64 checksums.
.PHONY: calico-signing-tools-image
calico-signing-tools-image: override ARCH=amd64
calico-signing-tools-image:
	$(DOCKER_BUILD) \
		--build-arg COSIGN_VERSION=$(shell yq -r '.cosign.version' $(SIGNING_TOOLS_VERSIONS)) \
		--build-arg COSIGN_SHA256=$(shell yq -r '.cosign.checksum.sha256.amd64' $(SIGNING_TOOLS_VERSIONS)) \
		--build-arg SYFT_VERSION=$(shell yq -r '.syft.version' $(SIGNING_TOOLS_VERSIONS)) \
		--build-arg SYFT_SHA256=$(shell yq -r '.syft.checksum.sha256.amd64' $(SIGNING_TOOLS_VERSIONS)) \
		-t $(CALICO_SIGNING_TOOLS):$(CALICO_SIGNING_TOOLS_IMAGETAG)-amd64 -f calico-signing-tools/Dockerfile calico-signing-tools/
	$(MAKE) BUILD_IMAGES=$(CALICO_SIGNING_TOOLS) retag-build-images-with-registries VALIDARCHES=amd64 LATEST_IMAGE_TAG=$(CALICO_SIGNING_TOOLS_IMAGETAG) IMAGETAG=$(CALICO_SIGNING_TOOLS_IMAGETAG)

.PHONY: calico-signing-tools-cd
calico-signing-tools-cd: calico-signing-tools-image var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_SIGNING_TOOLS) retag-build-images-with-registries push-images-to-registries IMAGETAG=$(BRANCH_NAME) LATEST_IMAGE_TAG=$(CALICO_SIGNING_TOOLS_IMAGETAG) VALIDARCHES=amd64 EXCLUDEARCH="$(EXCLUDEARCH)"

################################################################################
# Calico rust-build image with Rust toolchain.
################################################################################

CALICO_RUST_BUILD_IMAGETAG ?= latest

.PHONY: calico-rust-build-image
calico-rust-build-image: register
	$(DOCKER_BUILD) -t $(CALICO_RUST_BUILD):latest-$(ARCH) -f calico-rust-build/Dockerfile calico-rust-build/
	$(MAKE) BUILD_IMAGES=$(CALICO_RUST_BUILD) retag-build-images-with-registries VALIDARCHES=$(ARCH) IMAGETAG=$(CALICO_RUST_BUILD_IMAGETAG)

.PHONY: calico-rust-build-image-all
calico-rust-build-image-all: $(addprefix sub-calico-rust-build-image-,$(VALIDARCHES))
sub-calico-rust-build-image-%:
	$(MAKE) calico-rust-build-image ARCH=$*

.PHONY: calico-rust-build-cd
calico-rust-build-cd: calico-rust-build-image var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_RUST_BUILD) retag-build-images-with-registries push-images-to-registries IMAGETAG=$(BRANCH_NAME) EXCLUDEARCH="$(EXCLUDEARCH)"

.PHONY: push-calico-rust-build-manifests
push-calico-rust-build-manifests: var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_RUST_BUILD) push-manifests IMAGETAG=$(BRANCH_NAME) EXCLUDEARCH="$(EXCLUDEARCH)"

################################################################################
# Calico tinygo image with TinyGo + Go for WebAssembly builds (amd64 + arm64
# — TinyGo upstream does not publish Linux ppc64le/s390x tarballs).
################################################################################

CALICO_TINYGO_IMAGETAG ?= latest

.PHONY: calico-tinygo-image
calico-tinygo-image: register
	$(DOCKER_BUILD) -t $(CALICO_TINYGO):latest-$(ARCH) -f calico-tinygo/Dockerfile calico-tinygo/
	$(MAKE) BUILD_IMAGES=$(CALICO_TINYGO) retag-build-images-with-registries VALIDARCHES=$(ARCH) IMAGETAG=$(CALICO_TINYGO_IMAGETAG)

.PHONY: calico-tinygo-image-all
calico-tinygo-image-all: $(addprefix sub-calico-tinygo-image-,amd64 arm64)
sub-calico-tinygo-image-%:
	$(MAKE) calico-tinygo-image ARCH=$*

.PHONY: calico-tinygo-cd
calico-tinygo-cd: calico-tinygo-image var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_TINYGO) retag-build-images-with-registries push-images-to-registries IMAGETAG=$(BRANCH_NAME) VALIDARCHES=$(ARCH)

.PHONY: push-calico-tinygo-manifests
push-calico-tinygo-manifests: var-require-one-of-CONFIRM-DRYRUN var-require-all-BRANCH_NAME
	$(MAKE) BUILD_IMAGES=$(CALICO_TINYGO) push-manifests IMAGETAG=$(BRANCH_NAME) EXCLUDEARCH="ppc64le s390x"

################################################################################
# Clean up
################################################################################

.PHONY: clean
clean:
	rm -fr calico-binfmt/bin calico-go-build/bin
	-docker image rm -f $$(docker images $(CALICO_BASE) -a -q)
	-docker image rm -f $$(docker images $(CALICO_BINFMT) -a -q)
	-docker image rm -f $$(docker images $(CALICO_GO_BUILD) -a -q)
	-docker image rm -f $$(docker images $(CALICO_RUST_BUILD) -a -q)
	-docker image rm -f $$(docker images $(CALICO_TINYGO) -a -q)
