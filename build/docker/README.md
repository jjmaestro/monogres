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

The images are tagged `ghcr.io/monogres/monogres/<image>:latest`.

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
`build/.bazelversion` change. It records each build in a lock file, and
`make -C build/docker clean` removes them.

`push-image` and `pull-image` push and pull the image's tag on ghcr.io. Both
log in first, with a GitHub token.

## 🏃 Running

`run-image` starts the container from `debian-rbe` and opens a shell in
it. With `DETACHED=true` it runs in the background instead, until stopped:

```sh
make -C build/docker run-image
make -C build/docker run-image USE_CACHE=true DETACHED=true
```

`build/` is mounted at `/src/workspace`, read-write, which is the working
directory. It is also mounted read-only at `/src/repo`.
The container starts as root to set up its volumes, then runs as `postgres`
with the host user's UID and group. Files it writes in the mounts belong to
that user.
The container is named `bzlsndbx-monogres_<arch>`, after the host's arch.

The container runs `--privileged`. Bazel's hermetic Linux sandbox needs it,
and without it Bazel silently runs without that sandbox.

With `USE_CACHE=true`, a volume keeps Bazel's cache, the shell history and
`~/.bazelrc` across containers. The first run seeds it with the image's
cache.

`run-image` takes these options:

- `CONTAINER_NAME`, or `CONTAINER_NAME_SUFFIX` to append to the default
  name. Several containers can then run side by side.
- `USE_CACHE`: `true` mounts the cache volume. Off by default.
- `CACHE_VOLUME_NAME`, or `CACHE_VOLUME_NAME_SUFFIX` to append to the
  default, `bzlcache-<container name>`. A suffix also turns `USE_CACHE` on,
  unless `USE_CACHE=false` is set.
- `DETACHED`: `true` runs the container in the background.
- `BIND_MOUNTS`: space-separated `NAME=PATH` pairs. Each `PATH` is mounted
  read-only at `/src/NAME`, for a local clone that a `local_path_override`
  points at.
- `TMPFS_OUTPUT_BASE`: `true` puts Bazel's output bases in RAM, a tmpfs of
  `TMPFS_OUTPUT_BASE_SIZE` (12g by default) at `/bzl-tmp`. The repository
  cache stays in the cache volume, so nothing is downloaded again.
- `ARCH`: the platform to run, `uname -m` by default.
