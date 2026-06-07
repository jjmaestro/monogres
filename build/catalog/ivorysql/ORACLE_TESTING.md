# IvorySQL oracle-mode tests

The IvorySQL lane runs the PostgreSQL-mode suites only. The oracle-mode suites
need a cluster initialized with `initdb -m oracle`, which the lane doesn't set
up, so they don't run.

## What runs

`@ivory//<v>/<opt>/tests/...` holds the same suites as the postgres lane: core
regress, isolation, the procedural languages and TAP. The contrib suites run in
`@ivory_ext//contrib/...`. [`TESTING.md`](../../monoext/TESTING.md) describes
the layout.

## What doesn't run

- The main oracle regress suite, `src/oracle_test/regress`.
- The oracle contrib and PL suites: `ivorysql_ora`, `ora_btree_gin`,
  `ora_btree_gist` and `plisql`. `metadata.test_overrides` in `repo.json`
  excludes them.

IvorySQL's `initdb` defaults to oracle mode, but its meson build runs the tests
in PostgreSQL mode (`-m pg`). The oracle suites run only through make, so the
meson introspect doesn't list them. They also take IvorySQL's own oracle
`pg_regress`, which starts the cluster on two ports: the oracle parser handles
only the connections to the oracle port.

The oracle runtime itself is built and works: the oracle types (`number`,
`varchar2` and the oracle `date`), the oracle parser, PL/iSQL and the
`ivorysql_ora` extension. Only its tests stay out of the lane.

## Running them

The codegen renders the main oracle suite from an `oracle` block in the
catalog's `metadata.test`, run against an oracle-mode cluster. The IvorySQL
catalog declares no such block, and the oracle `pg_regress` that
`src/oracle_test/regress/meson.build` defines isn't part of the test build.
