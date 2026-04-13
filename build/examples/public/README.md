# `monoext` in one test

This package is the smallest downstream consumer of `monoext`. Its
[`BUILD.bazel`](BUILD.bazel) holds one `build_test`, which builds a target from
each hub: the default PostgreSQL `:tar` from `@pg`, citus from `@pg_ext`, and
the `libssl-dev` package from `@pg_pkgs`.

```sh
bazel test //public:consumer
```

The hubs come from the `monoext.monogres(...)` call in this workspace's
`MODULE.bazel`. The [`monoext` README](../../monoext/README.md) describes their
labels and exports.
