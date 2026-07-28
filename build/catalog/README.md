# `catalog/`

The data `monoext` builds from. It lists every version monogres can build,
of Postgres, its forks and their extensions, with its source archive,
patches and Debian packages. `build/MODULE.bazel` passes a flavor's
`repo.json`, the extensions' `index.json` and a lock file to
`monoext.monogres(...)`.

Some files are written by hand and the rest are generated. Never edit a
generated file: change its input and regenerate it.

## Layout

`<flavor>` is `postgres`, the base flavor, or a fork of Postgres. Each
flavor has its own directory with the same layout.

| Path | Contents |
| --- | --- |
| `<flavor>/repo.json` | Versions, and how to build them |
| `<flavor>/patches/` | Source patches |
| `<flavor>/introspect/` | Generated: per version and option set |
| `extensions/<name>/repo.json` | An extension: versions, how to build |
| `extensions/<name>/metadata/` | What each version's archive ships |
| `extensions/<name>/patches/` | Source patches |
| `extensions/<name>/tests/` | Scripts its `integration` tests run |
| `extensions/<name>/introspect/` | Generated: the tests its build finds |
| `extensions/<name>/cargo/` | A pgrx extension's locks, per version |
| `extensions/contrib/` | Generated: contrib extensions |
| `extensions/index.json` | Generated: every extension |
| `locks/<hub>_pkgs.lock` | Generated: Debian packages for one hub |

## `repo.json`

Every `repo.json` has four top-level keys, in this order: `version`, the
schema version (`1`); `sources`; `versions`; and `metadata`. `sources`
names one archive source, such as `gh`, with a URL template.
`download_archives` fills the template from the source's fields and each
version's fields. `versions` maps each version to its `sha256` and the
fields its URL needs, such as `tag`.

`metadata` says how to build each version. A key that applies to some
versions takes a spec: a version range with an optional `/<arch>` suffix,
such as `"*"`, `">=17.0"` or `"16.*/amd64"`.

A flavor's `metadata`:

- `flavor`: the flavor's name, `postgres` when absent. It selects the
  flavor's build rules in `monoext`.
- `build_options`: per build option, the versions that support it.
- `introspect`: per version and option set, the label of its introspect.
- `patches`: `{label, spec}` entries. A patch applies to the versions its
  spec matches.
- `deps`: Debian packages by kind (such as `buildtime` and `runtime`), then
  by distro, release and spec.
- `test_overrides`: per test suite, settings for the test harness, or an
  `exclude` with the reason.
- `test`: test suites declared by hand, per version spec, beside the ones
  the introspect lists.
- `extra_sources`: more archives that join the source tree, such as a
  fork's extensions. Each names its own index JSON of sources and versions.

An extension's `metadata`:

- `compatible_with`: per flavor, then per extension version, the base
  versions it builds against. Without it, an extension builds against every
  flavor; with it, against the flavors it lists.
- `patches` and `deps`: as for a flavor, matched against its versions.
- `test_ext`: `smoke` names the extensions a test creates, with any
  `preload`. `test` declares upstream suites per version spec, each with a
  `kind`, such as `regress`.
  A `manual` suite renders a placeholder that runs only by hand.
  An `integration` suite runs a script against several clusters.
- `build_system`: `pgxs` (the default), `cmake` or `pgrx`.
- `build_args`: `configure` flags or CMake `-D` entries, with tokens for
  paths inside the sysroot.
- `remap_paths`: per sysroot `*-config` script, path substitutions, so the
  paths the script prints point inside the sysroot.
- `crate_dir`: a pgrx crate's directory below the source root.
- `build_data`: files a build script would download, each pinned by URL and
  `sha256`.
- `sql_source`: the install SQL the archive ships, used instead of
  generating it.

## Per-version metadata

`extensions/<name>/metadata/<version>/` records what that version's archive
ships. `control.json` holds the settings of its `.control` file, with
Postgres's defaults for `superuser`, `trusted` and `relocatable` where the
file leaves them out. `META.json` is its PGXN metadata, when it has one.
Both keep upstream's text. Add and remove them with the version.

## pgrx locks

`extensions/<name>/cargo/<version>/Cargo.lock` is the lock that version
builds with: cargo runs with `--locked`, and each crates.io crate the lock
pins is fetched by its `sha256`. `git.json` beside it pins what the lock
takes from git: per revision, the archive URL, its `sha256` and the
directory of each crate in it.

## Generated files

Regenerate them from `build/`, in the dev container, in this order:

1. `locks/<hub>_pkgs.lock`, after a `deps` change or a new apt snapshot:
   `bazel run @<hub>_pkgs//deb/lock:update`.
2. `<flavor>/introspect/*.json`, after a change to the flavor's versions,
   patches or build: `bazel run //tools:gen_<hub>_introspect_jsons`, where
   `<hub>` is the flavor's hub name in `build/MODULE.bazel`.
3. `extensions/contrib/`, after the introspects change:
   `bazel run //catalog/extensions:update_contrib`.
4. `extensions/index.json`, after an extension is added or removed:
   `bazel run //catalog/extensions:update_index`.
5. `extensions/<name>/introspect/*.json`, after an extension's build
   changes: `bazel run //catalog/extensions:update_ext_introspect`.

The introspect generators build every version and option set, so they are
slow. Each version and option set also has a `+test` introspect, from
its test-enabled build, which drives the test lane.
`bazel test //catalog/extensions:check_ext_introspect` fails when an
extension's introspect no longer matches what its build finds.

`bazel test //catalog/extensions/...` fails when `index.json` or
`contrib/` is stale. The `introspect-coverage` hook checks the introspect
JSONs against each flavor's `repo.json`.

prek formats the JSON, except the introspects. Hand-written files keep
their key order; `index.json`, `contrib/` and `metadata/` get sorted keys.

## Adding a version

Add it to `versions` with its `sha256`, then check the specs in `patches`
and `deps`.
For a flavor, add its option sets to `metadata.introspect`, and
regenerate the introspects, contrib and the index.
For an extension, record its `metadata/<version>/` files, and extend
`compatible_with`.
For a pgrx extension, add its `cargo/<version>/Cargo.lock` too.
If the Debian packages change, update the lock.

## Adding an extension

Create `extensions/<name>/repo.json` with its `sources`, `versions` and
`metadata`, and a `patches/BUILD.bazel` if it has patches.
Record each version's `metadata/<version>/` files.
Then update the lock if it has `deps`, and regenerate the index and its
introspect.

## Adding a patch

Name it `NNNN-<version>-<description>.patch`, where `NNNN` orders the series
and `<version>` is the version it was written against. Put it in the
`patches/` directory, whose `BUILD.bazel` exports every `*.patch`, and list
it in `metadata.patches` with a spec. When later versions need a different
body, add a copy named for the first such version and split the specs.
