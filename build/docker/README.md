# 🐳 `build/docker`

The dev container: the Debian image that Bazel runs in, and the `make`
targets that build it and run it. Run them from the repo root:

```sh
make -C build/docker <target>
```

## 📦 Images

`gen-image` builds `debian-rbe`, the image that Bazel runs in. It has
bazelisk, which runs the Bazel version in `build/.bazelversion`, and the
system packages the build needs (the `DEPS_*` lists in the `Makefile`).
`TARGET=debug` builds `debian-debug` instead, which adds editors, debugging
tools and shell completion for `bazel`.

```sh
make -C build/docker gen-image
make -C build/docker gen-image TARGET=debug
```

Each Debian release has its own image, and `RELEASE` in
`build/MODULE.bazel` picks which one. The release's version is the image
tag, as in `ghcr.io/monogres/monogres/debian-rbe:13`. Its codename and apt
snapshot date pick the Debian base image. The sandbox mounts the image's
dynamic loader, which must come from the same glibc as the release's
sysroot.

By default `gen-image` builds both `linux/amd64` and `linux/arm64` images.
Set `BUILD_PLATFORMS` to build one:

```sh
make -C build/docker gen-image BUILD_PLATFORMS=linux/amd64
```

On Linux, a multi-platform build needs Docker's containerd image store. Turn
it on in `/etc/docker/daemon.json`:

```json
{
  "features": {
    "containerd-snapshotter": true
  }
}
```

`gen-image` builds again only when `Dockerfile.debian`, the `Makefile` or
`build/.bazelversion` change. It records each build in a lock file per image
and release, and `make -C build/docker clean` removes them.

`push-image` logs in to ghcr.io and pushes the release's image. The package
is public, so `pull-image` needs no login.

The build is reproducible: the same inputs give the same image digest.
`SOURCE_DATE_EPOCH` is midnight UTC of the release's apt snapshot day, the
base image is pinned by digest, and each download is checked against its
checksum. `check-reproducible` builds the image twice from scratch and
compares the digests:

```sh
make -C build/docker check-reproducible
```

## 🏃 Running

`run-image` starts the container from `debian-rbe` and opens a shell in
it. With `DETACHED=true` it runs in the background instead, until stopped:

```sh
make -C build/docker run-image
make -C build/docker run-image USE_CACHE=true DETACHED=true
```

It runs `check-image` first, which pulls the release's image if it isn't
local. The check fails unless the image is the release's Debian version and
has the static binaries the sandbox mounts.

The repo is mounted at `/src/repo` and `build/` at `/src/workspace`, the
working directory. Both are read-write.
The container starts as root to set up its volumes, then runs as `postgres`
with the host user's UID and group. Files it writes in the mounts belong to
that user.
The container is named `bzlsndbx-monogres_<arch>`, after the host's arch.

The container runs `--privileged`. Bazel's hermetic Linux sandbox needs it,
and without it Bazel silently runs without that sandbox.

The image's `/etc/bazel.bazelrc` stops each Bazel server after 30 idle
minutes, or when memory runs low. Each module runs its own server.

With `USE_CACHE=true`, a volume keeps Bazel's cache, the shell history and
`~/.bazelrc` across containers. The first run seeds it with the image's
cache.
Each release has its own volume: Bazel doesn't track what the sandbox mounts
from the image, so another release's cached outputs would look valid. The
volume records its release, and `run-image` refuses a volume seeded for
another one.

`run-image` takes these options:

- `CONTAINER_NAME`, or `CONTAINER_NAME_SUFFIX` to append to the default
  name. Several containers can then run side by side.
- `USE_CACHE`: `true` mounts the cache volume. Off by default.
- `CACHE_VOLUME_NAME`, or `CACHE_VOLUME_NAME_SUFFIX` to append to the
  default, `bzlcache-<container name>-debian<version>`. A suffix also turns
  `USE_CACHE` on, unless `USE_CACHE=false` is set.
- `DETACHED`: `true` runs the container in the background.
- `BIND_MOUNTS`: space-separated `NAME=PATH` pairs. Each `PATH` is mounted
  read-only at `/src/NAME`, for a local clone that a `local_path_override`
  points at.
- `TMPFS_OUTPUT_BASE`: `true` puts Bazel's output bases in RAM, a tmpfs of
  `TMPFS_OUTPUT_BASE_SIZE` (12g by default) at `/bzl-tmp`. The repository
  cache stays in the cache volume, so nothing is downloaded again.
- `MEMORY` and `CPUS`: the container's limits, three quarters of the host's
  memory and all but one of its CPUs by default. Bazel sizes its jobs to
  them. Empty means no limit.
- `ARCH`: the platform to run, `uname -m` by default.

`exec-image` runs a command in the running container, as `postgres` in
`/src/workspace`. `EXEC_CMD` and `EXEC_ARGS` set the command; it's a shell by
default. The Bazel pre-commit hooks run this way.

```sh
make -C build/docker exec-image EXEC_CMD=bazel EXEC_ARGS="test //..."
```

`exec-image` runs `check-container` first, which fails when the container
doesn't run this checkout's release image. Restart it with `run-image` after
a release change.

`make -s -C build/docker container-name` prints the container's name.

## 🗄️ Download proxy

A caching HTTP proxy on the host can serve Bazel's downloads. It's opt-in,
and it works only in the container: it reaches the host as
`host.docker.internal`, which `run-image` maps to the host's gateway.

1. Copy `build/.bazel_downloader.cfg.user.tmpl` to
   `build/.bazel_downloader.cfg.user`. It sends every download to the proxy
   at `host.docker.internal:8080` first, then to the original URL.
2. Add the `--downloader_config` line from `build/.bazelrc.user.tmpl` to
   `build/.bazelrc.user`.

The `.user` file replaces `build/.bazel_downloader.cfg`, so it keeps that
file's rewrites too. Every workspace that opts in needs its own copy.

When the proxy is down, repository downloads fall back to the original URL,
but module registry fetches fail.
