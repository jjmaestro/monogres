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

## Tests

The test lane runs the test-enabled build's suites: core regress,
isolation, the PLs, contrib and TAP. `metadata.test` declares its suites,
and `metadata.test_overrides` tunes them.

```sh
bazel test @openhalo//1beta1/full/tests/...
```

Contrib suites run in `@openhalo_ext//contrib/<name>/<version>/tests`.

openHalo's admin database is `halo0root`, and its server logs to CSV by
default. A patch in `patches/` adapts upstream's Perl TAP framework to both.

[OPENHALO_TESTING.md](OPENHALO_TESTING.md) covers the lane in detail.
