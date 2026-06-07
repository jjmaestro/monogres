# IvorySQL test modules

The IvorySQL lane excludes all 43 `src/test/modules` suites. IvorySQL's test
build installs the modules where its clusters don't look for them, so
`CREATE EXTENSION` fails on each one. `metadata.test_overrides` in `repo.json`
lists the exclusions, from `brin` to `xid_wraparound`.

## The layout mismatch

The test build installs IvorySQL's own files under `lib/postgresql/` and
`share/postgresql/`, and its clusters search there. The test modules install
under the bare `lib/` and `share/extension/`:

```text
file                  IvorySQL test tar             postgres test tar
regress.so            lib/postgresql/               lib/postgresql/
plpgsql.control       share/postgresql/extension/   share/extension/
test_rbtree.so        lib/                          lib/
test_rbtree.control   share/extension/              share/extension/
```

So on IvorySQL, `CREATE EXTENSION test_rbtree` looks in
`share/postgresql/extension/` and reports the extension as not available. The
harness's `--dlpath` points at `lib/postgresql/`, which misses the module
libraries the same way. The postgres test build keeps its extensions in the
bare `share/extension/`, so its module suites pass, for example
`@pg//17.6/full/tests/test/modules/test_rbtree:test_rbtree`.

## Running them

The module suites pass only when the modules and the core share one layout:
the modules install under IvorySQL's prefix, or the core uses the bare one.
The test build's module install is in `monoext/private/base/pg_build.bzl`, and
the harness derives `--dlpath` in `monoext/private/test/regress_runner.sh`.

Without the exclusions, the suites render under
`@ivory//<v>/<opt>/tests/test/modules/` and fail with
`extension "<name>" is not available`.
