# IvorySQL

[IvorySQL](https://github.com/IvorySQL/IvorySQL) is a fork of PostgreSQL
with Oracle compatibility. monogres builds it as the `ivorysql` flavor, in
the `@ivory` hub.

| Version | PostgreSQL base | Upstream tag |
| --- | --- | --- |
| 3.0 | 16 | `IvorySQL_3.0` |
| 4.0 | 17 | `IvorySQL_4.0` |
| 5.0 | 18 | `IvorySQL_5.0` |

IvorySQL builds with Meson and takes PostgreSQL's option sets unchanged.
The one difference is the install prefix, `/ivorysql`. `patches/` holds the
PostgreSQL patches ported to IvorySQL, and fixes to IvorySQL's own Meson
build.

## Hubs

- `@ivory`: each version and option set, with the same layout as `@pg`.
- `@ivory_ext`: its contrib, and the external extensions compatible with it.
- `@ivory_pkgs`: its Debian packages, locked in `../locks/ivory_pkgs.lock`.

Regenerate its introspects with
`bazel run //tools:gen_ivory_introspect_jsons`. The
[catalog README](../README.md) covers the rest.

## Tests

The test lane runs the test-enabled build's PostgreSQL-mode suites: core
regress, isolation, TAP and the PLs.

```sh
bazel test @ivory//5.0/full/tests/...
```

`metadata.test_overrides` excludes the `src/test/modules` suites and the
Oracle-mode suites: `ivorysql_ora`, `ora_btree_gin`, `ora_btree_gist` and
`plisql`. Contrib suites run in
`@ivory_ext//contrib/<name>/<version>/tests`.

[ORACLE_TESTING.md](ORACLE_TESTING.md) explains why the Oracle-mode suites
don't run.
[MODULES_TESTING.md](MODULES_TESTING.md) explains why the `src/test/modules`
suites don't run.
