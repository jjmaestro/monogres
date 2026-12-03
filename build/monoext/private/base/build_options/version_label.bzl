"""
The label a build appends to its PostgreSQL version.

PostgreSQL's `extra_version` option (`--with-extra-version` under autoconf) is
appended to the version number to make `PG_VERSION`: what `psql` prints on
connecting (`psql (18.7 (PostgreSQL full))`), what `SHOW server_version` and
`pg_config --version` report, and the start of `version()`. It can only be
APPENDED: the number always comes first, and clients and tools that parse
`server_version` rely on that. A label in parentheses after it is the shape
Debian's and Ubuntu's packages use (`16.4 (Ubuntu 16.4-0ubuntu0.24.04.2)`).

The label is a template rendered per build with `str.format`:

- `{flavor}`: the flavor's name for humans (`PostgreSQL`, `Babelfish for
  PostgreSQL`; `flavors.bzl` `display_name`).
- `{flavor_name}`: the flavor's name in the catalog (`postgres`, `babelfish`,
  `ivorysql`, `openhalo`; the keys of `flavors.bzl` `FLAVORS`), one word, for a
  label that is a single token such as `(Acme postgres-full+1)`.
- `{option_set}`: the option set, as it is named (`barebones`, `minimal`,
  `regular`, `full`).
- `{version}`: the flavor's own version (`18.7`; `5.1` for Babelfish 5.1).
- `{pg_base_version}`: the PostgreSQL release it is built on (`18.7`; `17.4`
  for Babelfish 5.1).

monogres renders `DEFAULT_TEMPLATE`. A module that builds on it replaces the
template with the `monoext.version_label` tag (`monoext.bzl`).
"""

DEFAULT_TEMPLATE = " ({flavor} {option_set})"

# The label reaches a build script inside double quotes (the Meson `-D` option
# rules_foreign_cc writes, the configure array `pg_build_make` writes), and a
# genrule's command expands `$` itself. These would end the quoting or be
# expanded; nothing a human label needs.
_FORBIDDEN = ["\"", "$", "`", "\\", "\n"]

def version_label(template, flavor, flavor_name, option_set, version, pg_base_version):
    """Renders the label one build appends to its PostgreSQL version.

    Args:
        template (string): The template; see the module docstring.
        flavor (string): The flavor's display name.
        flavor_name (string): The flavor's name in the catalog (`postgres`).
        option_set (string): The option set's name (`full`).
        version (string): The flavor's version.
        pg_base_version (string): The PostgreSQL release the flavor is built on.

    Returns:
        The rendered label (e.g. `" (PostgreSQL full)"`).
    """
    label = template.format(
        flavor = flavor,
        flavor_name = flavor_name,
        option_set = option_set,
        version = version,
        pg_base_version = pg_base_version,
    )
    for char in _FORBIDDEN:
        if char in label:
            fail("version label %r: %r is not allowed in it" % (label, char))
    return label
