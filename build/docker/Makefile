PROJECT_NAME := monogres
REPO := $(abspath $(lastword $(MAKEFILE_LIST))/../../..)

DOCKER := $(shell command -v docker || which docker)

ifndef DOCKER
$(error Can't find docker)
endif

# The active Debian release, `RELEASE` in build/MODULE.bazel. Each release has
# its own image: the sandbox mounts the image's dynamic loader, which must come
# from the same glibc as the release's sysroot.
DEBIAN_RELEASE := $(shell awk -f $(REPO)/build/docker/release.awk $(REPO)/build/MODULE.bazel)
DEBIAN_VERSION := $(word 1,$(DEBIAN_RELEASE))
DEBIAN_CODENAME := $(word 2,$(DEBIAN_RELEASE))
DEBIAN_SNAPSHOT := $(word 3,$(DEBIAN_RELEASE))
# Midnight UTC of the snapshot day: the image's timestamps, and the apt
# snapshot repro-sources-list.sh picks.
SOURCE_DATE_EPOCH := $(word 4,$(DEBIAN_RELEASE))

ifeq ($(SOURCE_DATE_EPOCH),)
$(error Can't read the active Debian release from build/MODULE.bazel)
endif

DOCKERFILE := debian
BASE_NAME := debian
TARGET ?= rbe
DOCKER_TARGET := $(if $(TARGET),$(BASE_NAME)-$(TARGET),$(BASE_NAME))
DOCKER_TARGET_LOCK := .$(DOCKER_TARGET)-$(DEBIAN_VERSION).lock
IMAGE_NAME := $(PROJECT_NAME)/$(DOCKER_TARGET)

REGISTRY := ghcr.io
GH_ORG := monogres
GH_REPO_URL := https://github.com/$(GH_ORG)/$(PROJECT_NAME)
TAG := $(REGISTRY)/$(GH_ORG)/$(IMAGE_NAME):$(DEBIAN_VERSION)

ARCH ?= $(shell uname -m)
USERNAME = postgres

BUILD_PLATFORMS ?= "linux/amd64,linux/arm64"

BASE_IMAGE=debian
# https://hub.docker.com/_/debian/tags: the release's image from the day of its
# apt snapshot.
BASE_IMAGE_TAG=$(DEBIAN_CODENAME)-$(DEBIAN_SNAPSHOT)-slim
# The build appends the digest to the tag: a registry can move a tag.
BASE_IMAGE_DIGEST_12 := sha256:f70dc8d6a8b6a06824c92471a1a258030836b26b043881358b967bf73de7c5ab
BASE_IMAGE_DIGEST_13 := sha256:26f98ccd92fd0a44d6928ce8ff8f4921b4d2f535bfa07555ee5d18f61429cf0c
BASE_IMAGE_DIGEST := $(BASE_IMAGE_DIGEST_$(DEBIAN_VERSION))
# https://github.com/bazelbuild/bazel
BAZEL_VERSION := $(shell cat $(REPO)/build/.bazelversion 2>/dev/null || echo 8.4.2)
# https://github.com/reproducible-containers/repro-sources-list.sh
REPRODUCIBLE_CONTAINERS_VERSION ?= 0.1.4
# https://github.com/bazelbuild/bazelisk
BAZELISK_VERSION ?= 1.27.0

# The checksums of what the image downloads. A version bump needs new ones,
# or the build fails.
REPRODUCIBLE_CONTAINERS_SHA256 := c125df9762b0c7233459087bb840c0e5dbfc4d9690ee227f1ed8994f4d51d2e0
BAZELISK_SHA256_AMD64 := e1508323f347ad1465a887bc5d2bfb91cffc232d11e8e997b623227c6b32fb76
BAZELISK_SHA256_ARM64 := bb608519a440d45d10304eb684a73a2b6bb7699c5b0e5434361661b25f113a5d
# https://releases.bazel.build/$(BAZEL_VERSION)/release/
BAZEL_SHA256_AMD64 := 4dc8e99dfa802e252dac176d08201fd15c542ae78c448c8a89974b6f387c282c
BAZEL_SHA256_ARM64 := 58e6042fc54f3bf5704452b579f575ae935817d4b842a76123f05fae6b1f9a83

# What the hermetic sandbox mounts from the image (build/.bazelrc.hermetic):
#
#   * bash-static: a static /bin/bash for `#!/bin/bash` scripts.
#   * busybox-static: one static binary for the POSIX tools. The image links
#     its applets into the sandbox's /usr/bin, and puts it on the image's
#     PATH as xz, gzip, bzip2 and awk (see Dockerfile.debian).
DEPS_HERMETIC_SANDBOX = \
	bash-static \
	busybox-static

# The same inputs build the same bytes: SOURCE_DATE_EPOCH dates the image,
# rewrite-timestamp clamps the files' times to it, and no provenance record
# carries the build's own times. rewrite-timestamp rules out unpacking at
# export; Docker unpacks the image when a container first runs it.
DOCKER_BUILD_ARGS = \
	--platform "$(BUILD_PLATFORMS)" \
	--build-arg SOURCE_DATE_EPOCH="$(SOURCE_DATE_EPOCH)" \
	--build-arg BASE_IMAGE="$(BASE_IMAGE)" \
	--build-arg BASE_IMAGE_TAG="$(BASE_IMAGE_TAG)@$(BASE_IMAGE_DIGEST)" \
	--build-arg REPRODUCIBLE_CONTAINERS_VERSION="$(REPRODUCIBLE_CONTAINERS_VERSION)" \
	--build-arg REPRODUCIBLE_CONTAINERS_SHA256="$(REPRODUCIBLE_CONTAINERS_SHA256)" \
	--build-arg BAZELISK_VERSION="$(BAZELISK_VERSION)" \
	--build-arg BAZELISK_SHA256_AMD64="$(BAZELISK_SHA256_AMD64)" \
	--build-arg BAZELISK_SHA256_ARM64="$(BAZELISK_SHA256_ARM64)" \
	--build-arg BAZEL_VERSION="$(BAZEL_VERSION)" \
	--build-arg BAZEL_SHA256_AMD64="$(BAZEL_SHA256_AMD64)" \
	--build-arg BAZEL_SHA256_ARM64="$(BAZEL_SHA256_ARM64)" \
	--build-arg DEPS_HERMETIC_SANDBOX="$(DEPS_HERMETIC_SANDBOX)" \
	--build-arg USERNAME="$(USERNAME)" \
	--build-arg HOMEDIR="/$(USERNAME)" \
	--label org.opencontainers.image.source="$(GH_REPO_URL)" \
	--label dev.monogres.debian.version="$(DEBIAN_VERSION)" \
	--output type=image,rewrite-timestamp=true,unpack=false \
	--provenance=false \
	--target "$(DOCKER_TARGET)" \
	--tag "$(IMAGE_NAME)"

CONTAINER_NAME_SUFFIX ?=
CONTAINER_NAME ?= bzlsndbx-$(PROJECT_NAME)_$(ARCH)$(CONTAINER_NAME_SUFFIX)

# The container's share of the host: three quarters of its memory and all
# but one of its CPUs. Bazel sizes its local jobs to these limits, and an
# out-of-memory kill stays inside the container. Empty means no limit.
MEMORY ?= $(shell awk '/^MemTotal:/ { printf "%dm", $$2 * 3 / 4 / 1024 }' /proc/meminfo 2>/dev/null)
CPUS ?= $(shell n=$$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN); echo $$((n > 1 ? n - 1 : 1)))

# One cache volume per release. Bazel doesn't track what the sandbox mounts
# from the image, so another release's cached outputs would look valid.
CACHE_VOLUME_NAME_SUFFIX ?=
CACHE_VOLUME_NAME ?= bzlcache-$(CONTAINER_NAME)-debian$(DEBIAN_VERSION)$(CACHE_VOLUME_NAME_SUFFIX)

# A non-empty CACHE_VOLUME_NAME_SUFFIX makes caching default on, but an
# explicit USE_CACHE (e.g. USE_CACHE=false) still wins.
ifeq ($(CACHE_VOLUME_NAME_SUFFIX),)
USE_CACHE ?= false
else
USE_CACHE ?= true
endif

ifneq ($(USE_CACHE),false)
CACHE_MOUNTS := --mount type=volume,src=$(CACHE_VOLUME_NAME),dst=/cache

# Seed the cache volume once, owned by $(USERNAME), and link it into $HOME.
# The chown runs only then: the volume grows to hold the whole output base.
# .seeded records the release, and a volume seeded for another one is refused.
CACHE_SETUP_SCRIPT := \
	if [ ! -f /cache/.seeded ]; then \
		mkdir -p /cache/bazel-cache; \
		cp -a /$(USERNAME)/.cache/. /cache/bazel-cache/.; \
		touch /cache/bash_history /cache/bazelrc; \
		echo $(DEBIAN_VERSION) > /cache/.seeded; \
		chown -R $(USERNAME) /cache; \
	fi; \
	[ "$$(cat /cache/.seeded)" = $(DEBIAN_VERSION) ] || { \
		echo "$(CACHE_VOLUME_NAME) is not seeded for Debian $(DEBIAN_VERSION)" >&2; \
		exit 1; \
	}; \
	rm -rf /$(USERNAME)/.cache; \
	ln -sf /cache/bazel-cache /$(USERNAME)/.cache; \
	ln -sf /cache/bash_history /$(USERNAME)/.bash_history; \
	ln -sf /cache/bazelrc /$(USERNAME)/.bazelrc;
else
CACHE_MOUNTS :=
CACHE_SETUP_SCRIPT :=
endif

# Opt-in RAM output base. Bazel's output base (per-workspace execroot + action
# scaffolding) is a mass of tiny files; on a slow-backed cache volume its churn
# dominates. With TMPFS_OUTPUT_BASE=true, put it on a RAM tmpfs and keep the
# downloaded repository_cache on the persistent /cache volume so nothing is
# re-fetched. Off by default; regenerable, so RAM volatility is fine. Bounded by
# host RAM (the container is unlimited), sized via TMPFS_OUTPUT_BASE_SIZE.
TMPFS_OUTPUT_BASE ?= false
TMPFS_OUTPUT_BASE_SIZE ?= 12g
TMPFS_OUTPUT_BASE_DIR := /bzl-tmp
TMPFS_REPO_CACHE ?= /cache/bazel-cache/repos

ifeq ($(TMPFS_OUTPUT_BASE),true)
# `exec` is required: bazel extracts its install base (embedded JDK + server
# binaries) here and must execute them. Docker's `--mount type=tmpfs` forces
# noexec, so use the `--tmpfs` form, which accepts mount options.
TMPFS_MOUNTS := --tmpfs $(TMPFS_OUTPUT_BASE_DIR):rw,exec,nosuid,nodev,size=$(TMPFS_OUTPUT_BASE_SIZE)

# Write an ephemeral system bazelrc: output bases -> tmpfs, downloads persist.
# Uses double-quoted echo (not printf with single quotes) because this whole
# script is embedded in the entrypoint's `bash -c '...'`; single quotes would
# close that string early.
TMPFS_SETUP_SCRIPT := \
	mkdir -p $(TMPFS_OUTPUT_BASE_DIR) $(TMPFS_REPO_CACHE); \
	chown $(USERNAME) $(TMPFS_OUTPUT_BASE_DIR) $(TMPFS_REPO_CACHE); \
	echo "startup --output_user_root=$(TMPFS_OUTPUT_BASE_DIR)" > /etc/bazel.bazelrc; \
	echo "common --repository_cache=$(TMPFS_REPO_CACHE)" >> /etc/bazel.bazelrc;
else
TMPFS_MOUNTS :=
TMPFS_SETUP_SCRIPT :=
endif

DETACHED ?= false

ifeq ($(DETACHED),false)
EXEC_CMD := /bin/bash
EXEC_ARGS :=
RUN_MODE := --tty --interactive
else
EXEC_CMD := sleep
EXEC_ARGS := infinity
RUN_MODE := --detach
endif

# The container starts as root (--user root) so the entrypoint can run the
# cache setup. It then drops privileges to $(USERNAME) via setpriv.
#
# NOTE: HOME must be set explicitly because the container starts as root,
# so HOME defaults to /root. Without this, bash sources /root/.bashrc which
# the non-root user can't read. Setting HOME to the user's actual home dir
# (e.g. /postgres) fixes .bashrc, .cache, and other dotfile lookups.
#
# NOTE: Docker must run WITHOUT rootless mode and WITHOUT userns-remap, so
# that host UIDs map 1:1 to container UIDs. The entrypoint gives $(USERNAME)
# the host user's UID (HOST_UID) and adds the host user's GID (HOST_GID) to
# its groups, so it owns what it writes to the bind mounts.
ENTRYPOINT_SCRIPT := \
	set -xeuo pipefail; \
	usermod --uid "$$HOST_UID" $(USERNAME); \
	$(CACHE_SETUP_SCRIPT) \
	$(TMPFS_SETUP_SCRIPT) \
	USER_UID=$$(getent passwd $(USERNAME) | cut -d: -f3); \
	USER_GID=$$(getent passwd $(USERNAME) | cut -d: -f4); \
	export HOME=$$(getent passwd $(USERNAME) | cut -d: -f6); \
	exec setpriv \
		--reuid=$$USER_UID \
		--regid=$$USER_GID \
		--groups=$$USER_GID,0,$$HOST_GID \
		-- $(EXEC_CMD) $(EXEC_ARGS)

# Extra read-only bind mounts. Space-separated NAME=PATH pairs.
# Each is mounted at /src/NAME:ro inside the container.
# Example: BIND_MOUNTS="bazel_download_archives=/home/user/repos/bazel_download_archives"
BIND_MOUNTS ?=

EXTRA_VOLUME_FLAGS := $(foreach mount,$(BIND_MOUNTS),\
	--volume "$(lastword $(subst =, ,$(mount)))":/src/$(firstword $(subst =, ,$(mount))):ro)

all:
	@echo $(REPO)
	@echo "Run make gen-image to generate $(TARGET) image and "
	@echo "make gen-image TARGET=debug to make the debug image "
	@echo "(it will build all the rest since debug depends on "
	@echo "all of the previous images)"

.PHONY: all

# The image must be the release's: its Debian version, and the static binaries
# the sandbox mounts (build/.bazelrc.hermetic).
CHECK_IMAGE_SCRIPT = \
	. /etc/os-release; \
	[ "$$VERSION_ID" = $(DEBIAN_VERSION) ] || { \
		echo "$(TAG) is Debian $$VERSION_ID, not $(DEBIAN_VERSION)" >&2; \
		exit 1; \
	}; \
	for f in /usr/bin/bash-static /usr/local/lib/sandbox-bin/busybox; do \
		[ -x "$$f" ] || { echo "$(TAG) has no $$f" >&2; exit 1; }; \
	done

check-image:
	$(DOCKER) run --rm --platform "linux/$(ARCH)" --entrypoint /bin/sh $(TAG) -c '$(CHECK_IMAGE_SCRIPT)'

.PHONY: check-image

run-image: check-image
	# NOTE:
    # MUST RUN --privileged so that Bazel --experimental_use_hermetic_linux_sandbox works!
    # OTHERWISE IT JUST SILENTLY CONTINUES WITHOUT HERMETIC SANDBOX!!?
	$(DOCKER) run \
		--platform "linux/$(ARCH)" \
		--name "$(CONTAINER_NAME)" \
		--privileged \
		--init \
		--rm \
		$(if $(MEMORY),--memory "$(MEMORY)") \
		$(if $(CPUS),--cpus "$(CPUS)") \
		$(RUN_MODE) \
		--user "root" \
		--group-add root \
		--group-add "$(shell id -g)" \
		--env HOST_UID="$(shell id -u)" \
		--env HOST_GID="$(shell id -g)" \
		--add-host=host.docker.internal:host-gateway \
		--volume "$(REPO)":/src/repo:rw \
		--volume "$(REPO)/build":/src/workspace:rw \
		$(CACHE_MOUNTS) \
		$(TMPFS_MOUNTS) \
		$(EXTRA_VOLUME_FLAGS) \
		--workdir /src/workspace \
		--entrypoint /bin/bash \
		$(TAG) \
		-c '$(ENTRYPOINT_SCRIPT)'

.PHONY: run-image

# A container started from another release's image would run this checkout
# against the wrong loader and libc.
check-container:
	@image=$$($(DOCKER) inspect --format '{{.Config.Image}}' "$(CONTAINER_NAME)"); \
	[ "$$image" = "$(TAG)" ] || { \
		echo "$(CONTAINER_NAME) runs $$image, not $(TAG): restart it with make run-image" >&2; \
		exit 1; \
	}

.PHONY: check-container

exec-image: check-container
	$(DOCKER) exec $(RUN_MODE) \
		--user "$(USERNAME)" \
		--workdir /src/workspace \
		"$(CONTAINER_NAME)" \
		$(EXEC_CMD) $(EXEC_ARGS)

.PHONY: exec-image

gen-image: $(DOCKER_TARGET_LOCK)

.PHONY: gen-image

$(DOCKER_TARGET_LOCK): Dockerfile.$(DOCKERFILE) $(MAKEFILE_LIST) $(REPO)/build/.bazelversion
	$(DOCKER) build --file "$<" $(DOCKER_BUILD_ARGS) . && \
	$(DOCKER) image tag $(IMAGE_NAME) $(TAG) && \
	touch "$@"

# Builds the image twice from scratch: equal digests show the build is
# reproducible.
CHECK_REPRODUCIBLE_SCRIPT = \
	dir=$$(mktemp -d) && \
	for i in 1 2; do \
		$(DOCKER) build --no-cache --iidfile "$$dir/$$i" --file Dockerfile.$(DOCKERFILE) $(DOCKER_BUILD_ARGS) . || exit 1; \
	done && \
	if [ "$$(cat "$$dir/1")" = "$$(cat "$$dir/2")" ]; then \
		echo "$(TAG) is reproducible: $$(cat "$$dir/1")"; \
	else \
		echo "$(TAG) is not reproducible: $$(cat "$$dir/1") != $$(cat "$$dir/2")" >&2; \
		exit 1; \
	fi

check-reproducible:
	@$(CHECK_REPRODUCIBLE_SCRIPT)

.PHONY: check-reproducible

# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
# https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry
# https://docs.github.com/en/packages/learn-github-packages/connecting-a-repository-to-a-package
push-image: gen-image
	@echo "Log in with your GitHub user and a token with the write:packages scope."
	$(DOCKER) login $(REGISTRY) && \
	$(DOCKER) push $(TAG)

.PHONY: push-image

# The package is public: pulling needs no login.
pull-image:
	$(DOCKER) pull $(TAG)

.PHONY: pull-image

container-name:
	@echo "$(CONTAINER_NAME)"

.PHONY: container-name

test:
	@echo "No tests; run project-level tests instead"

.PHONY: test
clean:
	rm -f .*.lock

.PHONY: clean
