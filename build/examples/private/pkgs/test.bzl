"""
Private e2e tests for the `@pg_pkgs` hub.

Checks a sample of packages against what `@pg_pkgs` resolves: the test depends
on each pinned version for each listed arch, so a version the hub doesn't
resolve fails the build. The per-PG sysroots live in the `@pgbuildtime_<key>`
hubs, which the builds under `@pg//...` and `@pg_ext//...` exercise end to end.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

def _invariants_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.true(
        env,
        len(ctx.attr.packages) >= 1,
        "at least one sample package",
    )

    # every package has a non-empty version and at least one arch
    for p in json.decode(ctx.attr.package_info_json):
        asserts.true(env, p["package"] != "")
        asserts.true(env, p["version"] != "")
        asserts.true(env, len(p["archs"]) >= 1)

    return unittest.end(env)

_invariants_test = unittest.make(
    _invariants_test_impl,
    attrs = dict(
        packages = attr.string_list(mandatory = True),
        package_info_json = attr.string(mandatory = True),
        # `@pg_pkgs//deb/<pkg>/<arch>:<version>` for each sample: the hub
        # defines the target only for the version it resolved.
        resolved = attr.label_list(mandatory = True),
    ),
)

def e2e_tests(name, packages):
    """Checks a sample of `@pg_pkgs` packages against the hub.

    Args:
        name: test-suite name.
        packages: `{pkg: {archs: [...], version: ...}}`.
    """

    pkg_names = sorted(packages.keys())
    package_info = [
        dict(
            package = pkg,
            version = info["version"],
            archs = sorted(info["archs"]),
        )
        for pkg, info in sorted(packages.items())
    ]

    _invariants_test(
        name = "%s_invariants" % name,
        packages = pkg_names,
        package_info_json = json.encode(package_info),
        # Debian epochs (`1:...`) are spelled `1_...` in target names.
        resolved = [
            "@pg_pkgs//deb/%s/%s:%s" % (
                p["package"],
                arch,
                p["version"].replace(":", "_"),
            )
            for p in package_info
            for arch in p["archs"]
        ],
        size = "small",
    )
