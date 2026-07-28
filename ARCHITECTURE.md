# Architecture

Monogres builds PostgreSQL, its forks and their extensions with Bazel, from a
catalog of committed data. Every build is hermetic: it runs against Debian
sysroots pinned to a snapshot, for amd64 and arm64. This page maps the code and
links to the READMEs that hold the details.

- PostgreSQL 15.0 and every 16, 17 and 18 release through 16.11, 17.7 and
  18.1. Each builds in four option sets, from `barebones` to `full`.
- The forks: [IvorySQL](build/catalog/ivorysql/README.md),
  [openHalo](build/catalog/openhalo/README.md) and
  [Babelfish](build/catalog/babelfish/README.md).
- The contrib modules, and external extensions built with PGXS, CMake or pgrx.

The catalog is data: hand-written `repo.json` files and `metadata/`, plus
generated introspects, indexes and locks.

## Code map

| Path | Owns |
| --- | --- |
| `build/` | The root module, `monogres`, and its `.bazelrc` files |
| `build/catalog/` | Versions, extensions, patches and generated data |
| `build/monoext/` | The module extension: hubs, engines, test suites |
| `build/platforms/` | Platforms, the arch table, the Debian release |
| `build/toolchains/` | The LLVM, libc, Perl, Python and Rust toolchains |
| `build/tools/` | Generators, `tools/bazel`, the sandbox canary |
| `build/utils/` | Shared rules: `declare_outputs`, `cc_lib_sources` |
| `build/patches/` | Patches to Bazel dependencies |
| `build/tests/` | Unit tests of `monoext` |
| `build/docker/` | The dev container and RBE image |
| `build/sysroots/` | Module: sysroots from distribution packages |
| `build/starlark_utils/` | Module: Starlark code generation |
| `build/third_party/antlr/` | Module: the ANTLR4 tool jar, `@antlr_jar` |
| `build/examples/` | Module: a downstream user and end-to-end tests |
| `build/docs/` | Module: the Stardoc API pages |
| `nix/` | The dev shell flake and the hook definitions |
| `.pre-commit-hooks/` | Hook scripts |
| `rbe/` | Remote execution on Buildbarn, in k3d or EKS |

A module has its own `MODULE.bazel` and `.bazelversion`; `sysroots` and
`starlark_utils` also have `examples/` modules. See
[`build/README.md`](build/README.md) for the modules and the configs, and
[`CONTRIBUTING.md`](CONTRIBUTING.md) for the dev shell and the hooks.

## Data flow

```text
build/catalog/                         build/MODULE.bazel
  <flavor>/repo.json      --+
  extensions/index.json   --+-->  monoext.monogres(name = "<hub>", ...)
  locks/<hub>_pkgs.lock   --+                     |
            +-------------------------------------+------------+
            v                         v                        v
         @<hub>                  @<hub>_ext               @<hub>_pkgs
     PostgreSQL builds           extensions             Debian packages
            |                         |                        |
            v                         v                        v
     pg_build (meson)          ext_build: PGXS,        @sysroots: a sysroot
     pg_build_make (make)      CMake or pgrx            per deps kind
            |                         |
            v                         v
  :tar  :tar.dev  :tar.test   <ext>/<ext_v>/<base_v> tar
            |                         |
            +------------+------------+
                         v
         generated suites, run by regress_runner.sh
```

Each `monoext.monogres(...)` call creates three hub repos. The hubs are `pg`,
`ivory`, `openhalo` and `babelfish`. Repository rules generate their BUILD
files from the catalog and the committed introspects.
[`build/monoext/README.md`](build/monoext/README.md) documents their labels.

`@<hub>_pkgs` resolves each version's Debian dependencies against the lock.
`@sysroots` turns each deps kind (`buildtime`, `runtime`, `test`) into a
sysroot. The engines compile against those sysroots with the toolchains:
`@llvm_sysroot` (clang and lld), `@libc_sysroot`, `@perl_sysroot`,
`@python_sysroot` and `@rust_toolchain`.

## Cross-cutting concerns

- Debian release: `RELEASES` in `build/MODULE.bazel` holds each release's
  facts, and `RELEASE` picks the active one, Debian 13. `.bzl` and BUILD files
  read it from `@platform_debian//:versions.bzl`.
  `build/examples/MODULE.bazel` keeps a copy, and the dev container's image
  follows it.
- Arch: `build/platforms/targets.bzl` maps each arch to its CPU, and
  `arch_select()` picks a value per arch. `build/tools/bazel` adds
  `--config=host-<arch>` for the host. `--config=target-<arch>` picks the
  arch to build for.
- Flavors and option sets: `metadata.flavor` in a `repo.json` selects an entry
  in `build/monoext/private/base/build_options/flavors.bzl`. The entry holds
  the option sets, the build options and the build system per version.
- Exec and target: tools run on the host, and libraries come from the target.
  `@llvm_sysroot` and the `buildtime` kind's `exec_sysroot_tar` resolve for
  the host. `exec_files` from `@sysroots` wraps a label that way.
- Sandbox: `build/.bazelrc.hermetic` lists what the empty chroot mounts from
  the dev container. Every module links that file. See
  [`build/docker/README.md`](build/docker/README.md) for the container.

## Invariants

- Every action runs in the hermetic sandbox. `//tools:sandbox_canary_test`
  fails in any module whose build can see the host.
- Generated data is committed, and regenerated in a fixed order: see
  [`build/catalog/README.md`](build/catalog/README.md#generated-files).
- Introspect JSONs are sanitized: paths and versions become placeholders such
  as `<PG_VERSION>` and `<MULTIARCH>`. Keep them whole; the hubs resolve them.
- Hub BUILD files are generated. Change the catalog or the generator, never
  the generated files.
- `build/MODULE.bazel` overrides apply only in the root module, so
  `build/examples/MODULE.bazel` repeats them.
- A failing upstream test gets a source patch or a `test_overrides` entry,
  never a checked-in expected output.

## Test layers

- Unit tests: `bazel test //tests/...` in `build/` checks monoext's Starlark.
  `sysroots` and `starlark_utils` test their own.
- Catalog: `bazel test //catalog/extensions/...` checks `index.json`,
  `contrib/` and the extension introspects against their generators.
- End to end: `build/examples/` uses the hubs as a downstream module does.
- PostgreSQL suites: each version and option set runs upstream's regress,
  isolation and TAP suites against its `:tar.test`.
- External extensions: smoke, regress, TAP, integration and manual tiers.

[`build/monoext/TESTING.md`](build/monoext/TESTING.md) covers the suites,
their labels and their tags.

## Where to start

- Add a version, an extension or a source patch: follow
  [`build/catalog/README.md`](build/catalog/README.md#adding-a-version).
- Patch a Bazel dependency: add the patch under `build/patches/<module>/`, list
  it in that module's override in `build/MODULE.bazel`, and repeat the
  override in `build/examples/MODULE.bazel`.
- Add a Debian release: add it to `RELEASES` and its copy. Add the toolchains'
  `debian<version>.json` manifests and regenerate the locks. Then pin its
  images in `build/docker/Makefile` and `build/platforms/BUILD.bazel`.
