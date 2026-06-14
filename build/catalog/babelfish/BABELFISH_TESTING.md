# Babelfish tests

The Babelfish lane runs the upstream PostgreSQL suites of each version's base:
4.0 on PostgreSQL 16.1 and 5.1 on 17.4. Babelfish keeps stock PostgreSQL's
defaults, so the suites run unchanged. Its T-SQL, TDS and JDBC surfaces are
outside the lane.

```sh
bazel test @babelfish//5.1/full/tests/...
bazel test @babelfish_ext//contrib/...
```

[`TESTING.md`](../../monoext/TESTING.md) describes the layout, the tags and
the CPU reservation of the heavy TAP suites.

## What runs

The core regress, isolation, procedural language and TAP suites run in
`@babelfish`, and the contrib suites in `@babelfish_ext`. The make build
installs the whole tree, so 5.1 also runs the TAP suites of the PostgreSQL 17
backup tools: `pg_combinebackup`, `pg_walsummary` and `pg_createsubscriber`.

Three Babelfish extensions have no suite in the lane:

- `babelfishpg_tsql` and `babelfishpg_money` are excluded. Their tests live in
  the `babelfish_extensions` repository, which the build merges into
  `contrib/` only inside its action, so the source tree the harness reads
  lacks them. `babelfishpg_tsql` also needs a Babelfish-initialized cluster.
- `babelfishpg_unit` has no `pg_regress` suite: it is a test framework that
  other Babelfish tests drive over TDS.

## Stock defaults

Babelfish keeps the defaults PostgreSQL's TAP framework assumes, so it needs
no adaptation patch:

- The admin database is `postgres`.
- The server logs to stderr, with the logging collector off.
- The tools keep PostgreSQL's name and version in their `--help` and
  `--version` output.
