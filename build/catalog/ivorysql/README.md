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
