<!-- markdownlint-capture -->
<!-- markdownlint-disable MD013 MD033 MD041 -->
<p style="text-align: left;">
    <img src="logo.svg" alt="Monogres logo" title="logo" align="left" height="60" />
</p>
<!-- markdownlint-restore -->

# `Monogres`: The reproducible Postgres monorepo

[![pre-commit](
    ../../actions/workflows/pre-commit.yaml/badge.svg
)](../../actions/workflows/pre-commit.yaml)

**`Monogres`** builds [PostgreSQL] and a curated set of extensions from
upstream source, with [Bazel]. It pins every input, so that anyone can
reproduce a build. Other Bazel modules depend on it for those builds.

## 📦 What Monogres provides

| What                                   | Where             |
|----------------------------------------|-------------------|
| Postgres releases, in four option sets | [Option sets]     |
| IvorySQL: Oracle compatibility         | [IvorySQL]        |
| OpenHalo: MySQL compatibility          | [OpenHalo]        |
| Babelfish: SQL Server compatibility    | [Babelfish]       |
| Contrib and external extensions        | [Catalog README]  |
| `monoext`, the API for other modules   | [monoext README]  |
| Postgres's own test suites, per build  | [Testing]         |
| Building and testing in this repo      | [build/README.md] |

## 🚀 Quick start

A Bazel module uses Monogres through its `monoext` extension, called in its
`MODULE.bazel`:

```starlark
monoext = use_extension("@monogres//monoext:monoext.bzl", "monoext")
monoext.monogres(
    name = "pg",
    base = "@monogres//catalog/postgres:repo.json",
    deb_lock = "@monogres//catalog/locks:pg_pkgs.lock",
    extensions = "@monogres//catalog/extensions:index.json",
)
use_repo(monoext, "pg", "pg_ext", "pg_pkgs")
```

That brings in three hubs: `@pg` builds Postgres, `@pg_ext` builds the
extensions, and `@pg_pkgs` holds their Debian packages. Monogres isn't in a
Bazel registry, so add it with an override, as [build/examples/MODULE.bazel]
does. Copy that file's other overrides too: Bazel doesn't pass overrides on
from a dependency. The [monoext README] covers the hubs and their labels.

To build in this repo, enter the Nix dev shell ([CONTRIBUTING.md]) and start
the dev container, where Bazel runs:

```sh
make -C build/docker run-image USE_CACHE=true DETACHED=true
make -C build/docker exec-image
```

The second command opens a shell in `build/`. There, `bazel test //...` builds
and runs every test.

## 🐘 Option sets

Monogres builds Postgres 15.0 and every 16, 17 and 18 release through 16.11,
17.7 and 18.1. Each release builds in four option sets, from `barebones` to
`full`. Each set is a combination of compile-time options for a different use.

<details>
<summary>What each option set enables</summary>

|                 | `barebones` | `minimal` | `regular` | `full` |
|----------------:|:-----------:|:---------:|:---------:|:------:|
| `bonjour`       |             |           |           | X      |
| `contrib`       |             |           | X         | X      |
| `gssapi`        |             |           |           | X      |
| `icu`           |             |           | X         | X      |
| `ldap`          |             |           |           | X      |
| `libcurl`       |             |           |           | X      |
| `libnuma`       |             |           |           | X      |
| `liburing`      |             |           |           | X      |
| `libxml`        |             |           |           | X      |
| `libxslt`       |             |           |           | X      |
| `llvm`          |             |           | X         | X      |
| `lz4`           |             |           | X         | X      |
| `nls`           |             | X         | X         | X      |
| `pam`           |             |           |           | X      |
| `plperl`        |             |           |           | X      |
| `plpython`      |             |           | X         | X      |
| `pltcl`         |             |           |           | X      |
| `readline`      |             | X         | X         | X      |
| `selinux`       |             |           |           | X      |
| `ssl=openssl`   |             | X         | X         | X      |
| `systemd`       |             |           | X         | X      |
| `uuid=e2fs`     |             | X         | X         | X      |
| `zlib`          |             | X         | X         | X      |
| `zstd`          |             |           | X         | X      |

</details>

Postgres 15 predates the Meson build, so 15.0 builds with autoconf and make.
There, `full` is `regular` plus `bonjour` and `selinux`. Autoconf has no
counterpart to the Meson `auto_features` setting that turns on the rest.

## 🔒 Reproducible by design

Monogres aims for [Reproducible Builds]: the same source and tools build the
same bytes, so anyone can check that a published artifact matches its source.
Every release builds from its upstream source, and every input is pinned and
checksummed: sources, tools and binary dependencies. Every build runs in
Bazel's hermetic Linux sandbox, an empty chroot, against Debian sysroots
pinned to a snapshot date.

### 🩹 Patches

The build applies a few patches to each upstream release tag. They live in
[build/catalog/postgres/patches]. Most touch only the build system: they make
the build reproducible, fix build failures, or add build options. The goal is
to upstream them, so that newer releases need none.

The others backport upstream fixes. Older 16.x and 17.x releases get the JIT
fixes for LLVM 16 to 19, so their JIT compiles against newer LLVM releases.

## 🌱 Community

Monogres is an upstream project, not an end-user product: a foundation for
downstream Postgres distributions. It's licensed under the [Apache 2 License],
which lets Postgres vendors and contributors extend and adapt it.

[Issues] and [pull requests] are welcome. [CONTRIBUTING.md] covers the dev
shell, the checks and the build.

[Apache 2 License]: https://www.apache.org/licenses/LICENSE-2.0
[Babelfish]: build/catalog/babelfish/README.md
[Bazel]: https://bazel.build
[build/catalog/postgres/patches]: build/catalog/postgres/patches
[build/examples/MODULE.bazel]: build/examples/MODULE.bazel
[build/README.md]: build/README.md
[Catalog README]: build/catalog/README.md
[CONTRIBUTING.md]: CONTRIBUTING.md
[Issues]: ../../issues
[IvorySQL]: build/catalog/ivorysql/README.md
[monoext README]: build/monoext/README.md
[OpenHalo]: build/catalog/openhalo/README.md
[Option sets]: #-option-sets
[PostgreSQL]: https://postgresql.org
[pull requests]: ../../pulls
[Reproducible Builds]: https://reproducible-builds.org
[Testing]: build/monoext/TESTING.md
