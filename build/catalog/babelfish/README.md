# Babelfish

[Babelfish for PostgreSQL](https://babelfishpg.org) adds SQL Server
compatibility to PostgreSQL. monogres builds it as the `babelfish` flavor,
in the `@babelfish` hub.

| Version | PostgreSQL base | Upstream tag |
| --- | --- | --- |
| 4.0 | 16.1 | `BABEL_4_0_0__PG_16_1` |
| 5.1 | 17.4 | `BABEL_5_1_0__PG_17_4` |

Each version joins two archives. The first is
[postgresql_modified_for_babelfish](https://github.com/babelfish-for-postgresql/postgresql_modified_for_babelfish),
a fork of PostgreSQL. The second is
[babelfish_extensions](https://github.com/babelfish-for-postgresql/babelfish_extensions),
whose five `babelfishpg_*` extensions build as contrib of the joined tree.
`metadata.extra_sources` adds the second, and `ext.json` lists its versions.

Babelfish builds with autoconf+make, and `babelfishpg_tsql` also needs
ANTLR 4: the C++ runtime comes from the BCR, and the tool from
`build/third_party/antlr`. It takes PostgreSQL's option sets with two
changes: the install prefix is `/babelfish/<version>`, and `uuid` uses
`ossp`. `patches/` holds fixes to both archives.

## Hubs

- `@babelfish`: each version and option set, with the same layout as `@pg`.
- `@babelfish_ext`: its contrib, and the external extensions compatible
  with it.
- `@babelfish_pkgs`: its Debian packages, locked in
  `../locks/babelfish_pkgs.lock`.

Regenerate its introspects with
`bazel run //tools:gen_babelfish_introspect_jsons`. The
[catalog README](../README.md) covers the rest.

## Tests

The test lane runs the test-enabled build's PostgreSQL suites: core
regress, isolation, the PLs, contrib and TAP.

```sh
bazel test @babelfish//5.1/full/tests/...
```

Contrib suites run in `@babelfish_ext//contrib/<name>/<version>/tests`.

The T-SQL and TDS surfaces stay out of the lane. `metadata.test_overrides`
excludes `babelfishpg_tsql` and `babelfishpg_money`, whose test trees exist
only inside the build.

[BABELFISH_TESTING.md](BABELFISH_TESTING.md) covers the lane in detail.
