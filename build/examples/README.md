# 📎 Examples

This workspace uses monogres the way a downstream module does: it depends on
`monogres` through `local_path_override` and calls `monoext.monogres(...)` in
its `MODULE.bazel`, once per flavor: `@pg` for PostgreSQL, and `@ivory`,
`@openhalo` and `@babelfish` for its forks. That file is the wiring to copy; the
[`monoext` README](../monoext/README.md) explains what each call creates.

The workspace has two parts:

- `public/` is the smallest consumer: one `build_test` over a target from each
  hub. Read it first.
- `private/` holds the end-to-end tests. They load every hub's `all.bzl` and
  check what it describes.

## 🗂️ Structure

```text
examples/
├── public/              One build_test over @pg, @pg_ext and @pg_pkgs
└── private/
    ├── base/            @pg and the forks: CFG, VERSIONS and INTROSPECTIONS
    │   └── consumer/    @pg as a consumer sees it: deps of each kind, labels
    ├── ext/
    │   ├── consumer/    @pg_ext as a consumer sees it: target deps and labels
    │   ├── external/    External extensions: CFGS, REPOS and their targets
    │   └── contrib/     Contrib modules: CFGS_CONTRIB and their targets
    ├── pkgs/            @pg_pkgs: the packages and the sysroot keys
    └── test/            Generated test suites, run on the default @pg build
```

Each `private/` package tests in three steps:

1. Its `BUILD.bazel` loads the hub's `all.bzl`. A hub that misses or misnames
   a symbol fails here, before any test runs.
2. `*_invariants` tests, written with skylib's `unittest`, check the loaded
   data: names, versions, label shapes and compatibility.
3. `*_build` tests, written with `build_test`, build one or two targets of the
   area: the default PostgreSQL `:tar`, citus, pgcrypto or a sysroot.

The invariants cover every generated target and cost no build. The builds
cover the whole pipeline for a few targets. Unit tests of the helpers live in
`build/tests/monoext/`.

`private/test` runs a few of the generated suites the way a consumer would:
regress and isolation on the default `@pg` build, and the `cube` contrib suite.
They reuse the `:tar` the base tests build.

## ⚙️ Running

```sh
# Everything:
bazel test //...

# The public consumer:
bazel test //public:consumer

# One area of the end-to-end tests:
bazel test //private/ext/external/...

# The invariants only: seconds instead of minutes. Some generated suites are
# medium too, so private/test stays out by name.
bazel test --test_size_filters=small,medium -- //... -//private/test/...

# Everything but the public consumer, the one enormous test:
bazel test //... --test_size_filters=-enormous
```
