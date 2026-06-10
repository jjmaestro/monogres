# openHalo tests

The openHalo lane runs the upstream PostgreSQL 14 suites against openHalo
1beta1. A few suites are skipped, excluded or adjusted, each for a documented
openHalo divergence, and the `pg_stat_statements` suite fails as expected.

```sh
bazel test @openhalo//1beta1/full/tests/...
bazel test @openhalo_ext//contrib/...
```

[`TESTING.md`](../../monoext/TESTING.md) describes the layout, the tags and
the CPU reservation of the heavy TAP suites.

## Two defaults the TAP framework assumes

openHalo changes two defaults that PostgreSQL's Perl TAP framework,
`PostgresNode`, relies on:

- The default admin database is `halo0root`, not `postgres`. `PostgresNode`
  connects to `postgres`, and the tests name it in their SQL and connection
  strings.
- The server logs to csvlog with the logging collector on, so the logs land in
  `pgdata/diag/*.csv`. The framework reads the stderr logfile instead.

`patches/0001-1beta1-tap-adapt-postgresnode-for-openhalo.patch` adapts
`PostgresNode::init` for the tests: it recreates the `postgres` database and
restores stderr logging in each node's config. The upstream tests then run
unchanged. openHalo's own defaults stay as they are, since `src/test/perl`
isn't installed.

## Divergences

`metadata.test_overrides` in `repo.json` records each one, with its reason:

- `pgbench` skips `002_pgbench_no_server`: openHalo rebrands the `--help` and
  `--version` banner.
- `pg_dump` skips `002_pg_dump` and `010_dump_connstr`: `pg_dumpall` leaves out
  `halo0root`, not `postgres`, so it dumps the recreated `postgres` database.
- `pg_ctl` skips `004_logrotate`: log rotation cycles the csvlog files, and the
  test reads the stderr log.
- `pg_rewind` skips `002_databases`: its per-database results differ from
  upstream.
- `isolation` drops the `timeouts` spec: `lock_timeout` doesn't fire on a
  blocked `LOCK TABLE`.
- `postgres_fdw` accepts a cosmetic diff: `EXPLAIN` renders its column at a
  different width, and any other difference still fails.
- `tablefunc` is excluded: `connectby()` reads its start value as a column.
- `plpython` and its `hstore`, `ltree` and `jsonb` transforms are excluded:
  their raw tests are Python 2, and the lane runs the installed tree.
- `pg_stat_statements` is a known failure: openHalo's `untrack_dbnames` changes
  the expected output. The suite stays enabled, and it fails.
