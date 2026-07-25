# 🧩 `monoext`

`monoext` is the module extension that brings PostgreSQL builds, extensions and
their Debian dependencies into a Bazel module. One `monoext.monogres(...)` call
creates three hub repos. Their labels and their `all.bzl` exports are the API.

## 📦 Setup

```starlark
bazel_dep(name = "monogres")

monoext = use_extension("@monogres//monoext:monoext.bzl", "monoext")
monoext.monogres(
    name = "pg",
    base = "@monogres//catalog/postgres:repo.json",
    deb_lock = "@monogres//catalog/locks:pg_pkgs.lock",  # optional
    extensions = "@monogres//catalog/extensions:index.json",  # optional
)
use_repo(monoext, "pg", "pg_ext", "pg_pkgs")
```

`name` prefixes the three repos. `extensions` adds `@pg_ext`. `deb_lock` pins
the Debian packages; without it, or when it is stale, they resolve against the
release's snapshot when the repos are fetched.

monogres pins some of its own dependencies with overrides, and Bazel applies
overrides only in the root module. A downstream module repeats them. The
examples workspace is such a module, so
[`build/examples/MODULE.bazel`](../examples/MODULE.bazel) is the wiring to
copy.

## 🗃️ The hubs

| Repo       | Holds                                                   |
| ---------- | ------------------------------------------------------- |
| `@pg`      | PostgreSQL builds, one per version and option set       |
| `@pg_ext`  | External extensions, and the PostgreSQL contrib modules |
| `@pg_pkgs` | The Debian packages the builds depend on, per arch      |

### `@pg`

`@pg//:all.bzl` exports `VERSIONS`, `OPTION_SETS`, `DEFAULT_VERSION`, `ARCHS`,
`KINDS` and `CFG`. `CFG.targets` has one entry per version and option set, and
`CFG.default` is the default version with the last option set.
`@pg//:introspect.bzl` exports `INTROSPECTIONS`, the build metadata Meson
reports for each version and option set.

- `@pg//<v>/<opt>:tar`: the runtime, with the server, the client programs and
  the loadable modules. This is what a deployment ships.
- `@pg//<v>/<opt>:tar.dev`: the full install. It adds what an extension or a
  libpq client compiles against: headers, PGXS, pkg-config files and static
  archives.
- `@pg//<v>/<opt>:tar.test`: the test fixtures, from the same build with TAP
  tests enabled: the regress and isolation modules, the `src/test/modules`
  fixtures, the test programs and the TAP Perl driver.
- `@pg//<v>/<opt>/<arch>:tar`: `:tar`, built for one arch.
- `@pg//<v>`: `:tar` of the default option set.
- `@pg//<v>:dir` and `@pg//<v>:files`: the source tree.
- `@pg//<v>:toolchain`: make variables for genrules, one per program, such as
  `$(PG_CONFIG)`, plus `$(PG_INSTALL_DIR)`.
- `@pg//<v>:logs`: the build logs.
- `@pg//<v>/deps/<kind>:sysroot`: the Debian packages of a kind, flattened into
  one tree. `<kind>` is `buildtime`, `runtime` or `test`; `test` holds
  test-only packages, layered on `runtime` when tests run.
- `@pg//<v>/deps/<kind>/pkgs:<pkg>`: one of those packages.

Versions before 16 have no Meson build, so they build with autoconf and make.
Their option sets translate to `configure` flags. Their `:tar` is the full
install, headers and PGXS included, and `:tar.dev` is the same tree.

Each entry in `CFG.targets` carries its dependency labels too:
`target.deps.<kind>.sysroot` and `target.deps.<kind>.packages`. A kind with
no packages has no labels.

### `@pg_ext`

`@pg_ext//:all.bzl` exports `CFGS`, `REPOS` and `EXTENSIONS` for the external
extensions, and `CFGS_CONTRIB`, `REPOS_CONTRIB` and `CONTRIB_EXTENSIONS` for
the contrib modules. `@pg_ext//<ext>:repo.bzl` exports one extension's
`VERSIONS`, `DEFAULT_VERSION`, `METADATA`, `LOCK` and `REPO_NAME`.

- `@pg_ext//<ext>/<ext_v>/<base_v>:<base_v>`: the extension, built for one
  PostgreSQL version.
- `@pg_ext//<ext>`: its default version, built for the newest PostgreSQL it
  supports.
- `@pg_ext//<ext>:dir` and `@pg_ext//<ext>:files`: its default version's
  source tree.
- `@pg_ext//<ext>/<ext_v>/deps/<kind>:sysroot`: its Debian packages of a kind.
- `@pg_ext//contrib/<name>`: a contrib module, built for the default
  PostgreSQL.

An extension builds with PGXS or CMake, as its catalog entry says. Either way
its target is the same tar of the installed files.

Contrib modules build inside PostgreSQL, so they have no `deps` of their own.

### `@pg_pkgs`

`@pg_pkgs//deb/<pkg>:<pkg>` is a resolved Debian package, and
`@pg_pkgs//deb/<pkg>/<arch>:<arch>` is its build for one arch. With `deb_lock`
set, `bazel run @pg_pkgs//deb/lock:update` rewrites that file.

## 🧪 Examples

The examples workspace, [`build/examples`](../examples/README.md), uses every
hub from a downstream module. Its `public` package is the smallest consumer.
