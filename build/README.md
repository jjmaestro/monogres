# 🗂️ `build/`

This directory contains the Bazel repo to build PostgreSQL and many Postgres
extensions.

## 🧱 Building

First, start the dev container (see [`docker/README.md`]):

```sh
make -C docker run-image
```

Then, in the container, run the tests:

```sh
bazel test //...
```

`bazel test` builds only the tests and what they depend on
(`--build_tests_only` in `.bazelrc`). Every target together is the whole
Postgres version, option set and extension matrix, which takes hours. To build
all of it alongside the tests, add `--config=build-all`:

```sh
bazel test --config=build-all //...
```

[Target patterns] pick what to build or test: `//...` is every package below
the current one, and `//foo:all` every rule in package `//foo`.

Every build runs in the hermetic sandbox, so Bazel runs only in the dev
container. `tools/bazel` adds the host arch's dynamic loader.

## 🧩 Modules

`build/` is the root Bazel module. `monoext/` holds the module extension that
builds Postgres and its extensions, and `catalog/` the versions and patches
it builds from. These directories are modules of their own, each with its
own `MODULE.bazel` and `.bazelversion`:

- `docs/`: the Stardoc API pages (see [`docs/README.md`]).
- `examples/`: a downstream module that depends on this one, with a minimal
  public consumer and private end-to-end tests.
- `starlark_utils/`: Starlark helpers for code generation, with its own
  `examples/` and `docs/` modules.
- `sysroots/`: sysroot repos built from Linux distribution packages, with an
  `examples/` module.
- `third_party/antlr/`: the ANTLR4 Java tool jar, as `@antlr_jar`.

`.pre-commit-hooks/bazel-all-modules.sh` runs one Bazel command in every
module.

## ⚙️ Configs

`.bazelrc` names these configs, for `--config=<name>`:

- `hermetic-linux`: the hermetic sandbox (see below).
- `host-<arch>`: mounts the dynamic loader of the arch that actions run on.
- `target-<arch>`: the C/C++ toolchain and `--platforms` for `<arch>`.
- `hermetic-linux-<arch>`: all three, for a build on and for `<arch>`.
- `hermetic-linux-cross-<arch>`: a build for `<arch>` on a host of the other
  arch.
- `build-all`: with `bazel test`, also builds every target the pattern
  matches.
- `debug`: verbose failures, subcommands, sandbox debugging, and build events
  on BuildBuddy.
- `remote-buildbarn` with `linux-<arch>-buildbarn`: remote execution on the
  Buildbarn cluster in `rbe/`.
- `remote-buildbuddy` with `linux-<arch>-buildbuddy`: remote execution on
  BuildBuddy.
- `linux-<arch>`: the LLVM C/C++ toolchain for `<arch>`.
- `bes-buildbuddy`: uploads build events to BuildBuddy.

`.bazelrc.user` holds local flags, such as RBE tokens. Git ignores it;
`.bazelrc.user.tmpl` shows what goes in it.

## 🐧 Debian release

`RELEASES` in `MODULE.bazel` holds the facts of each Debian release this
repo builds against: its apt snapshot, its codename and its toolchain
versions. `RELEASE` picks the active one, Debian 13 (trixie). `.bzl` and
`BUILD` files read the same table from `@platform_debian//:versions.bzl`.
The dev container's image follows `RELEASE` too, so switching releases needs
the other image (see [`docker/README.md`]).

## 🔒 Hermetic sandbox

`.bazelrc` sets `build --config=hermetic-linux`, so every build runs each
action in an empty chroot. The chroot holds the action's inputs and the few
host paths that `.bazelrc.hermetic` mounts from the dev container. Network is
off, and a `requires-network` tag turns it on for one target. Every module
shares that file through a symlink, and `//tools:sandbox_canary_test` fails in
any module whose build can see the host.

The sandbox needs the dev container: it runs privileged, and its image has
the static `bash` and `busybox` that the chroot mounts.

The build runs on amd64 and arm64 hosts. The C/C++ toolchain comes from the
host's arch, and `target-<arch>` picks what it builds for.

## 📄 docs

See [`docs/README.md`].

[`docker/README.md`]: docker/README.md
[`docs/README.md`]: docs/README.md
[target patterns]: https://bazel.build/run/build#specifying-build-targets
