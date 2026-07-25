# 🧪 Testing

monoext runs PostgreSQL's own regression suites as Bazel tests. Each suite
runs in the hermetic sandbox against the test build of one version and option
set, with a throwaway cluster of its own.

## Running the suites

Run Bazel in the dev container (see [`build/README.md`](../README.md)), from
`build/`. The suites live in the `@pg` and `@pg_ext` hubs, so `//...` doesn't
reach them. Name them instead:

```sh
# One suite
bazel test @pg//18.1/full/tests/test/regress:regress

# Every suite of one version and option set
bazel test @pg//18.1/full/tests/...

# The contrib suites of one extension and version
bazel test @pg_ext//contrib/hstore/18.1/tests/...
```

A full lane is hundreds of suites, so scope each run to the change.
`--test_tag_filters` narrows it further (see [Tags](#tags)).

`build/examples` runs a slice of the suites the way a downstream module
would: `bazel test //private/test:pg_tests` there runs core regress,
isolation and the `cube` contrib suite for the default version and option
set.

On a failure, Bazel keeps the suite's `regression.diffs`, its `.out` files and
the server logs in `outputs.zip`, under the test's `bazel-testlogs` directory.

To repeat a suite without some of its tests, pass the names to the harness:

```sh
bazel test @pg//18.1/full/tests/test/regress:regress \
  --test_arg=--exclude-tests --test_arg=stats
```

## Where the suites come from

Each version and option set has a test-enabled build next to its production
one: the same options plus TAP tests, and injection points on meson builds.
Its install tree, `@pg//<v>/<opt>:tar.test`, holds what the suites need:
`pg_regress`, `psql`, `regress.so` and the test module fixtures.

The `+test` introspect of that build lists its suites. It is committed as
`catalog/postgres/introspect/postgres~<v>~<opt>+test.json`, and
`bazel run //tools:gen_pg_introspect_jsons` regenerates it. The hubs render one
`sh_test` per suite from it. Every test runs the same harness,
`monoext/private/test/regress_runner.sh`, which rebuilds the upstream
`pg_regress`, `pg_isolation_regress` or TAP command for the suite.

autoconf+make ships no list of its tests, so for a version built that way
`tools/pg_build_make_introspect.py` writes one at build time: it reads the
core schedules, the REGRESS and ISOLATION lists of each PL and contrib
Makefile, and the TAP `t/*.pl` files. Its suites get the same labels.

## Labels

The package path mirrors the PostgreSQL source tree, without `src/`:

| Suite | Label |
| --- | --- |
| Core regress | `@pg//<v>/<opt>/tests/test/regress:regress` |
| Isolation | `@pg//<v>/<opt>/tests/test/isolation:isolation` |
| A procedural language | `@pg//<v>/<opt>/tests/pl/plpgsql:plpgsql` |
| A test module | `@pg//<v>/<opt>/tests/test/modules/<name>:<name>` |
| A TAP file | `@pg//<v>/<opt>/tests/bin/pg_ctl/tap:001_start_stop` |
| Contrib | `@pg_ext//contrib/<name>/<v>/tests:<kind>` |

A suite that has a second kind gets a suffix: `:brin` and `:brin.isolation`.
Contrib suites run against the default option set's build.

Every test package also has a `:psql` target. `bazel run` on it starts a
throwaway cluster of that version and option set and opens `psql` on it.

## Tags

| Tag | Meaning |
| --- | --- |
| `regress` | Every suite. |
| `tap`, `isolation` | The suite's kind. |
| `cpu:4`, `cpu:20` | The suite reserves that many cores. |
| `requires-terminal` | The test needs a controlling terminal. |
| `requires-<group>` | The test needs an external service. |
| `external` | A suite of an external extension. |
| `smoke` | The `CREATE EXTENSION` check of an external extension. |
| `exclusive` | Bazel runs the test alone, with no other test running. |
| `integration` | A suite that runs across several clusters. |
| `non-hermetic` | A placeholder for a suite that runs only by hand. |

A heavy TAP suite starts several clusters, so it reserves 4 cores. A suite
that opens 20 connections reserves 20. The sandbox has no controlling
terminal, so the harness skips those tests and their suite still passes.
A test that needs a service also carries `requires-pg-test-extra`, and is
skipped unless its group is enabled (see
[Tests that need a service](#tests-that-need-a-service)).

Every suite starts a server, so the smallest size is `medium`. The heavy suites
and any suite with a timeout over 600 seconds are `large`. meson gives its
suites 1000 seconds, so every meson suite is `large`. The autoconf+make
introspect has no timeouts, so only the heavy suites are `large` there.

## Tests that need a service

Some TAP tests need what the sandbox can't provide. PostgreSQL gates them with
`PG_TEST_EXTRA`; here each group is a flag, off by default, so those tests
report SKIPPED instead of passing without running. The groups are `ssl`,
`ldap`, `kerberos`, `load_balance` and `wal_consistency_checking`. A lane that
provides the service enables its group:

```sh
bazel test @pg//18.1/full/tests/test/ssl/... \
  --//monoext/private/test:pg_test_extra_ssl
```

A downstream module names the flag as
`--@monogres//monoext/private/test:pg_test_extra_ssl`.

## Per-suite settings

`metadata.test_overrides` in a flavor's `repo.json` tunes a suite, keyed by its
name. The flat keys apply to every kind of the suite. A key named for a kind,
such as `isolation`, holds settings for that kind only.

| Key | Effect |
| --- | --- |
| `exclude` | Renders no target for the suite. The value says why. |
| `exclude_tests` | Drops the named tests. |
| `load_extension` | Loads the extensions into the test database first. |
| `encoding` | Creates the test database with that encoding. |
| `temp_config` | Adds a checked-in `.conf` to the cluster. |
| `tap_skip` | Skips the named TAP files, with a reason. |
| `golden_cosmetic` | Accepts a diff that changes only `psql` table rendering. |
| `note`, `known_failure` | Documentation only. |

## A flavor's lane

A flavor joins the test lane with `test = True` in its entry in
`monoext/private/base/build_options/flavors.bzl`, once its `+test` introspects
are committed. Its hub then renders the same layout.

## External extensions

An external extension is built as an artifact tar against each base version it
supports. Its suites live in `@pg_ext//<ext>/<ext_v>/<base_v>/tests`, next to
that build. They run against the base version's test build (`:tar.test`) of
the default option set, with the artifact unpacked over it.

`:smoke` runs `CREATE EXTENSION` for each of the extension's names in a
throwaway cluster. A broken build, install or load fails it, and it needs no
expected output. The extension's own `pg_regress` suites run from its source
tree, one target each.

A TAP suite, `kind: tap`, renders one target per `.pl` file and runs it with
the base version's `PostgreSQL::Test` modules. Its `locale` sets the
cluster locale for a suite that needs UTF-8. Its `exclusive` lists the `.pl`
files that measure elapsed time, so Bazel runs each of them alone.

A suite that can't run in the sandbox is declared with `kind: manual`. It
renders a placeholder tagged `manual` and `non-hermetic`, so wildcards skip
it, and running it fails with a pointer to the catalog. Its `note` says how
to run it by hand.

A suite that spans several clusters is declared with `kind: integration`.
It starts `num_clusters` clusters, each on its own port and with the
`preload` libraries loaded, and runs the suite's `assertion_script` against
them. The script's exit code is the result.

The suites come from the extension's committed test introspect, one per
extension version: `catalog/extensions/<ext>/introspect/<ext>~<ver>.json`.
`metadata.test_ext` in its `repo.json` adds settings to it, such as
`smoke.preload`, `load_extensions` or `exclude_tests`. An extension
without an introspect declares its suites there in full.

A PGXS build writes that introspect as it installs: it dry-runs
`make installcheck` and records the regress tests, the TAP files in `t/`
and the extension names in the installed `.control` files.
`bazel run //catalog/extensions:update_ext_introspect` copies them into the
catalog. `bazel test //catalog/extensions:check_ext_introspect` fails when
one drifts from what the build finds. Both build every extension, so the
check is a manual target.

pgvector, whose extension is named `vector`, has no introspect and declares
its suite in `repo.json` (its test list shortened here):

```json
"test_ext": {
  "smoke": {"extensions": ["vector"]},
  "test": {
    "*": {
      "regress": {
        "kind": "regress",
        "inputdir": "test",
        "load_extensions": ["vector"],
        "tests": ["bit", "btree", "cast"]
      }
    }
  }
}
```

```sh
bazel test @pg_ext//pgvector/0.8.2/18.1/tests/...
```

`smoke.extensions` defaults to the catalog name, and an empty list renders no
`:smoke`. `smoke.preload` adds libraries to `shared_preload_libraries`, and
`smoke.cascade` creates the extensions with `CASCADE`. Each suite sits under a
version spec of the base versions it runs on, `*` for all of them.
A suite whose test list differs by major keys its `tests` the same way, and
`exclude_tests` takes either a flat list or a map of version specs.
`monoext/private/test/schema.bzl` lists the suite fields.
