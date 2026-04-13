"""
Debian snapshot pin for every apt-resolution consumer in `monoext`.

Re-exports the active release's snapshot from `@platform_debian//:versions.bzl`
for monoext's apt consumers: `//catalog`'s shared `pg_pkgs.lock` and the
per-PG-version `@pgbuildtime_<key>` hubs. The toolchain sysroots in the root
`MODULE.bazel` read `RELEASE["apt_snapshot"]` from the same table, so a release
bump moves every lockfile in lockstep. After a bump, re-run each consumer's
`bazel run @<repo>//.../lock:update`.

The generic `@sysroots` module never bakes a snapshot pin of its own (every
`sysroots.<pkg>(...)` tag takes `snapshot` as an explicit arg).
"""

load("@platform_debian//:versions.bzl", "RELEASE")

SNAPSHOT = RELEASE.apt_snapshot
