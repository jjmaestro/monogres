# openHalo

[openHalo](https://github.com/HaloTech-Co-Ltd/openHalo) is a fork of
PostgreSQL 14.18 with MySQL wire-protocol and dialect compatibility.
monogres builds it as the `openhalo` flavor, in the `@openhalo` hub.

| Version | PostgreSQL base | Upstream tag |
| --- | --- | --- |
| 1beta1 | 14.18 | `v1.0-beta1` |

openHalo ships only an autoconf+make build, so monogres runs `./configure`
and `make`. It takes PostgreSQL's option sets with three changes: the
install prefix is `/openhalo/<version>`, `uuid` uses `ossp`, and `zstd` is
off, since PostgreSQL 14 has no `--with-zstd`.

## Hubs

- `@openhalo`: each version and option set, with the same layout as `@pg`.
- `@openhalo_ext`: its contrib, and the external extensions compatible with
  it.
- `@openhalo_pkgs`: its Debian packages, locked in
  `../locks/openhalo_pkgs.lock`.

Regenerate its introspects with
`bazel run //tools:gen_openhalo_introspect_jsons`. The
[catalog README](../README.md) covers the rest.
