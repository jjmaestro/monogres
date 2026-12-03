"""
Unit tests for monoext/private/base/build_options/version_label.bzl.

Covers:
- the default template, per flavor
- every placeholder, in a template that reorders them
- every flavor has a display name
- every flavor's catalog name renders as itself
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("//monoext/private/base/build_options:flavors.bzl", "FLAVORS")

# buildifier: disable=bzl-visibility
load(
    "//monoext/private/base/build_options:version_label.bzl",
    "DEFAULT_TEMPLATE",
    "version_label",
)
load("//tests:suite.bzl", _test_suite = "test_suite")

def _default_template_test_impl(ctx):
    """` (<flavor> <option set>)`, whatever the flavor."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        " (PostgreSQL full)",
        version_label(DEFAULT_TEMPLATE, "PostgreSQL", "postgres", "full", "18.7", "18.7"),
    )
    asserts.equals(
        env,
        " (Babelfish for PostgreSQL barebones)",
        version_label(
            DEFAULT_TEMPLATE,
            "Babelfish for PostgreSQL",
            "babelfish",
            "barebones",
            "5.1",
            "17.4",
        ),
    )

    return unittest.end(env)

default_template_test = unittest.make(_default_template_test_impl)

def _placeholders_test_impl(ctx):
    """Every placeholder renders, in any order, as often as it appears."""
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        " (regular Babelfish for PostgreSQL 5.1 on 17.4, Acme babelfish-regular+1)",
        version_label(
            " ({option_set} {flavor} {version} on {pg_base_version}, Acme {flavor_name}-{option_set}+1)",
            "Babelfish for PostgreSQL",
            "babelfish",
            "regular",
            "5.1",
            "17.4",
        ),
    )
    asserts.equals(
        env,
        "",
        version_label("", "PostgreSQL", "postgres", "full", "18.7", "18.7"),
    )

    return unittest.end(env)

placeholders_test = unittest.make(_placeholders_test_impl)

def _display_names_test_impl(ctx):
    """Every flavor names itself for humans."""
    env = unittest.begin(ctx)

    asserts.equals(env, {
        "babelfish": "Babelfish for PostgreSQL",
        "ivorysql": "IvorySQL",
        "openhalo": "openHalo",
        "postgres": "PostgreSQL",
    }, {name: flavor.display_name for name, flavor in FLAVORS.items()})

    return unittest.end(env)

display_names_test = unittest.make(_display_names_test_impl)

def _flavor_names_test_impl(ctx):
    """`{flavor_name}` is the flavor's catalog name, for every flavor."""
    env = unittest.begin(ctx)

    for name, flavor in FLAVORS.items():
        asserts.equals(
            env,
            " (%s-full)" % name,
            version_label(" ({flavor_name}-{option_set})", flavor.display_name, name, "full", "1", "1"),
        )

    return unittest.end(env)

flavor_names_test = unittest.make(_flavor_names_test_impl)

TEST_SUITE_NAME = "version_label"

TEST_SUITE_TESTS = dict(
    default_template = default_template_test,
    display_names = display_names_test,
    flavor_names = flavor_names_test,
    placeholders = placeholders_test,
)

test_suite = lambda: _test_suite(TEST_SUITE_NAME, TEST_SUITE_TESTS)
