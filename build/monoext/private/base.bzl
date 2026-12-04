"""
Public API for the base hub repo layer.

The base layer builds one flavor: PostgreSQL or a PG-derived database (IvorySQL,
OpenHalo, Babelfish). Each flavor provides its own `repo.json` and shares the
same hub generation pipeline.

This module runs in module extension context. It calls `Label()` and
`download_archives()` to create `@{name}_src`, registers per-version introspect
repos (lazy, only fetched when their data is loaded), computes build options for
each `version x option_set` combo, and delegates hub file generation to the
`base_repo` repo rule.
"""

load(
    "@download_archives//download/archives:extensions.bzl",
    download_archives = "archives",
)
load("@download_archives//lib:index.bzl", Index = "index")
load("@version_utils//version:version.bzl", Version = "version")
load("//monoext/private:pkgs.bzl", "pkgs_group")
load("//monoext/private:repo_names.bzl", "bind", "repo_names")
load("//monoext/private/base:compat.bzl", "is_compatible_with")
load("//monoext/private/base:hub.bzl", "base_repo")
load(
    "//monoext/private/base:introspect.bzl",
    "pg_introspect_paths_repo",
    "pg_introspect_version_repo",
)
load("//monoext/private/base:schema.bzl", _BaseSchema = "schema")
load(
    "//monoext/private/base/build_options:flavors.bzl",
    "DEFAULT_FLAVOR",
    "FLAVORS",
)
load("//monoext/private/base/build_options:helpers.bzl", _Helpers = "helpers")
load(
    "//monoext/private/base/build_options:version_label.bzl",
    "DEFAULT_TEMPLATE",
    "version_label",
)
load("//monoext/private/pkgs:schema.bzl", _PkgsSchema = "schema")
load("//monoext/private/test:introspect.bzl", "introspect_payload")

# Build options layered onto a production option set to produce its test-enabled
# sibling, rendered as the `{version}/{option_set}/test/` build by
# `versions.bzl`. Applied as a post-compute override on the options dict so it
# beats the production pins (`tap_tests` is pinned `disabled` in every set)
# without perturbing the production `:tar`. Flavor-agnostic: it speaks the Meson
# option vocabulary that `configure_args.bzl` also maps to autoconf `--enable-X`
# on the make path. Additive. injection_points is not here: the test variant
# enables it per version, where the catalog marks it compatible.
_TEST_OVERLAY = {
    "tap_tests": "enabled",
}

def _group_metadata(metadata):
    """The flavor's metadata with every option's deps folded into `deps`.

    What the flavor *requests* is the union: the hub has to be able to name a
    package that any option set needs, and the apt lock records the union of
    requested roots across groups, so folding these in rather than resolving per
    option set is what keeps one lock answering for all of them.

    Narrowing happens per target instead (`_option_excluded_packages`), which is
    the only place it can: an option set is a property of a build, not of the
    flavor.

    Args:
        metadata: The flavor's `repo.json` `metadata` block.

    Returns:
        A copy with `deps.<kind>.<distro>.<release>.<spec>` carrying the
        `option_deps` packages too. The input is left alone -- it is also what
        the build options and the test payload read.
    """
    option_deps = metadata.get("option_deps", {})
    if not option_deps:
        return metadata

    deps = {
        kind: {
            distro: {rel: dict(by_spec) for rel, by_spec in by_rel.items()}
            for distro, by_rel in by_distro.items()
        }
        for kind, by_distro in metadata.get("deps", {}).items()
    }

    for option in sorted(option_deps):
        for kind, by_distro in option_deps[option].items():
            by_distro_out = deps.setdefault(kind, {})
            for distro, by_rel in by_distro.items():
                by_rel_out = by_distro_out.setdefault(distro, {})
                for rel, by_spec in by_rel.items():
                    by_spec_out = by_rel_out.setdefault(rel, {})
                    for spec, packages in by_spec.items():
                        merged = {p: True for p in by_spec_out.get(spec, [])}
                        for package in packages:
                            merged[package] = True
                        by_spec_out[spec] = sorted(merged)

    return dict(metadata, deps = deps)

def _option_excluded_packages(option_deps, options, auto_features):
    """`{kind: {package: True}}` for the options this build does not have.

    Matched on the catalog's own package names, which is what
    `DepsInfo.packages` carries, and across every distro and release: a name
    belonging to the other release is not in the resolved list to begin with.

    Args:
        option_deps: The flavor's `metadata.option_deps` block.
        options: The Meson build options for this (version, option set).
        auto_features: The `--auto-features` value for the same.

    Returns:
        `{kind: {package: True}}`, empty when the build has every option.
    """
    excluded = {}

    for option, by_kind in option_deps.items():
        if _Helpers.option_enabled(options, auto_features, option):
            continue

        for kind, by_distro in by_kind.items():
            per_kind = excluded.setdefault(kind, {})
            for by_rel in by_distro.values():
                for by_spec in by_rel.values():
                    for packages in by_spec.values():
                        for package in packages:
                            per_kind[package] = True

    return excluded

def _filter_version_deps(version_deps, excluded):
    """The deps of one target: the flavor's, minus what its options turned off.

    Only `packages` (and the `pkgs_labels` parallel to it) narrow. The sysroot
    stays the group's, because a sysroot is a built tree and there is one per
    group -- it is read by the regress harness, never by an image, so the
    over-inclusion costs nothing shipped. The package labels are what
    `//postgres:cfg.bzl` hands to the layer, and they are the point of this.

    Args:
        version_deps: The flavor's `VersionDeps` for this version.
        excluded: From `_option_excluded_packages`.

    Returns:
        A `VersionDeps`; the input itself when nothing is excluded.
    """
    if not version_deps or not excluded:
        return version_deps

    kinds = {}
    for kind in _PkgsSchema.KINDS:
        info = getattr(version_deps, kind)
        drop = excluded.get(kind, {})

        if not info or not drop:
            kinds[kind] = info
            continue

        keep = [i for i, p in enumerate(info.packages) if p not in drop]
        if len(keep) == len(info.packages):
            kinds[kind] = info
            continue

        kinds[kind] = _PkgsSchema.DepsInfo.new(
            packages = [info.packages[i] for i in keep],
            pkgs_labels = [info.pkgs_labels[i] for i in keep],
            sysroot_labels_by_arch = info.sysroot_labels_by_arch,
            sysroot_tar_labels_by_arch = info.sysroot_tar_labels_by_arch,
        )

    return _PkgsSchema.VersionDeps.new(**kinds)

def create_base_src(ctx, hub_name, base_label):
    """Create base source repos, introspect repos, and return base_data.

    Parses the repo.json index, creates `@{hub_name}_src` (lazy per-version
    downloads via `download_archives`), and registers per-version introspect
    repos (lazy; only fetched when their data is loaded).

    Must be called from a module extension context.

    Args:
        ctx: Module extension context.
        hub_name: Apparent name of the base hub repo (the `tag.name` value).
        base_label: Label of the base flavor's `repo.json` index.

    Returns:
        A `BaseData` struct (see `//monoext/private/base:schema.bzl`).
    """
    src_repo = repo_names.base_src(hub_name)
    index = Index.new(src_repo, ctx.read(base_label))
    metadata = index.metadata
    versions = sorted(index.repos.keys())

    flavor = metadata.get("flavor", DEFAULT_FLAVOR)
    if flavor not in FLAVORS:
        fail("Unknown flavor %r in %s (known: %s)" % (
            flavor,
            base_label,
            sorted(FLAVORS.keys()),
        ))

    download_archives(
        ctx = ctx,
        name = src_repo,
        index = base_label,
        patches = {
            Label(patch["label"]): patch["spec"]
            for patch in metadata.get("patches", [])
        },
        version_scheme = "pgver",
    )

    # Multi-source support: `metadata.extra_sources` declares sibling tarballs
    # to download alongside the primary source tree. Each entry has its own
    # `repo.json`-shaped index file (with its own sources/versions/patches),
    # which we hand to `download_archives` to produce a parallel set of
    # per-version repos. The build wrapper (`pg_build_make`) merges these into
    # the primary tree at `contrib_dir` at build time.
    extra_sources = {}
    for key, ext_config in metadata.get("extra_sources", {}).items():
        ext_index = Label(ext_config["index"])
        ext_repo = "{src}_{key}".format(src = src_repo, key = key)
        ext_index_data = json.decode(ctx.read(ext_index))
        ext_metadata = ext_index_data.get("metadata", {})
        download_archives(
            ctx = ctx,
            name = ext_repo,
            index = ext_index,
            patches = {
                Label(patch["label"]): patch["spec"]
                for patch in ext_metadata.get("patches", [])
            },
            version_scheme = "pgver",
        )
        extra_sources[key] = struct(
            repo = ext_repo,
            contrib_dir = ext_config.get("contrib_dir", ""),
            # Names (relative to `<extra_path>/<contrib_dir>/`) to skip during
            # the post-install PGXS pass. The merge step still copies these
            # subdirs (so peer overlays can `#include` their headers); only
            # `pg_build_make`'s `pgxs_install_extras` honors the list. Default
            # empty, an escape hatch for overlay contribs that need build-env
            # pieces not plumbed through the PGXS pass.
            exclude = ext_config.get("exclude", []),
        )

    # register per-version introspect repos (lazy, no downloads at this point)
    introspect_meta = metadata.get("introspect", {})
    introspect_repos = {}
    introspect_paths_repos = {}

    flavor_mod = FLAVORS[flavor]

    for v, repos in index.repos.items():
        if not repos:
            continue

        introspect_jsons = introspect_meta.get(v, {})
        if not introspect_jsons:
            continue

        jsons_by_label = {
            label: option_set
            for option_set, label in introspect_jsons.items()
            if label
        }

        # Per-version build system (the postgres flavor splits on version:
        # PG <= 15.x -> make, PG 16.0+ -> meson). Threaded into Layer 2 so the
        # introspect repo knows whether to read `meson_options.txt` and
        # `contrib/<name>/meson.build` (Meson) or skip those reads (make sources
        # have no equivalent; their introspect JSONs already encode the
        # installed paths without the source-side metadata).
        build_system = flavor_mod.build_system(v)

        introspect_repo_name = repo_names.pg_introspect(hub_name, v)
        base_src_ver = repo_names.base_src_version(hub_name, v)
        f = bind(src = base_src_ver, v = v, source = repos[0].source)
        pg_introspect_version_repo(
            name = introspect_repo_name,
            version = v,
            pg_src_version_dir = f("@{src}//{v}/{source}:BUILD.bazel"),
            introspect_jsons = jsons_by_label,
            build_system = build_system,
        )
        introspect_repos[v] = introspect_repo_name

        paths_repo_name = repo_names.pg_introspect_paths(hub_name, v)
        pg_introspect_paths_repo(
            name = paths_repo_name,
            version = v,
            flavor = flavor,
            introspect_jsons = jsons_by_label,
        )
        introspect_paths_repos[v] = paths_repo_name

    return _BaseSchema.BaseData.new(
        default_version = versions[-1],
        introspect_repos = introspect_repos,
        introspect_paths_repos = introspect_paths_repos,
        metadata = metadata,
        pkgs_group = pkgs_group(
            flavor,
            versions,
            _group_metadata(metadata),
            version_scheme = Version.SCHEME.PGVER,
        ),
        source_repo = src_repo,
        versions = versions,
        flavor = flavor,
        extra_sources = extra_sources,
    )

def _build_entries(
        base_data,
        versions_deps,
        hub_name,
        layered_deps = {},
        version_label_template = DEFAULT_TEMPLATE,
        exec_properties = {}):
    """Build JSON-encoded `BaseEntry` values for base_repo, one per base version.

    Args:
        base_data: `BaseData` struct from `create_base_src`.
        versions_deps: `{version: VersionDeps}` from `create_pkgs()`.
        hub_name: Apparent name of the base hub (the `tag.name` value), used to
            pre-qualify all `@{hub_name}//...` alias labels baked onto each
            `BaseTarget` (`artifact`, `source.{dir,files}`, `deps.*`) and each
            `BaseEntry.source` before the JSON boundary.
        layered_deps: `{version: {entry name: DepsInfo}}` -- the runtime deps of
            the entries carved out of the install tree into layers of their own.
            See `BaseEntry.new`.
        version_label_template: The template of the label each build appends to
            its PostgreSQL version (`extra_version`); see `version_label.bzl`.
        exec_properties: The `exec_properties` of every build of this flavor
            (`monoext.exec_properties`); empty asks for nothing.

    Returns:
        Dict of `{version: json_encoded_entry}`.
    """
    metadata = base_data.metadata
    source_repo = base_data.source_repo
    build_options_metadata = metadata.get("build_options", {})
    option_deps = metadata.get("option_deps", {})
    flavor_mod = FLAVORS[base_data.flavor]
    entries = {}

    for version in sorted(base_data.versions):
        vd = versions_deps.get(version) or _PkgsSchema.VersionDeps.new()

        # Per-version build system selector. The `postgres` flavor splits per
        # version (PG <= 15.x → make, PG 16.0+ → meson); other flavors return a
        # constant.
        build_system = flavor_mod.build_system(version)

        # Upstream PostgreSQL base for this flavor version (postgres: the
        # version itself; forks: the PG release they track). Lets the build
        # wrapper gate PG-version-specific tooling on the real PG version, not
        # the flavor's own version number, and names the release downstream
        # labels an image with.
        #
        # The catalog is the source of truth: `metadata.pg_base_version` is a
        # per-version map, read off the fork's own `configure.ac`. The flavor
        # module answers only for a flavor whose catalog does not carry one,
        # which is `postgres`, where the version is its own answer.
        pg_base_version = (
            metadata.get("pg_base_version", {}).get(version) or
            flavor_mod.pg_base_version(version)
        )

        # Per-target snapshot of extra_sources: `{key: {dir, contrib_dir,
        # exclude}}` where `dir` is a per-version `:dir` filegroup label on the
        # sibling source repo created in `create_base_src`. The build wrapper
        # consumes this at the BUILD-file level to merge sibling trees into the
        # primary build tree.
        per_version_extras = {
            key: {
                "contrib_dir": src.contrib_dir,
                "dir": "@{repo}//{v}:dir".format(repo = src.repo, v = version),
                "exclude": src.exclude,
            }
            for key, src in base_data.extra_sources.items()
        }

        targets = []
        for option_set in flavor_mod.OPTION_SETS:
            options, auto_features = flavor_mod.build_options(
                version,
                option_set,
                build_options_metadata,
            )

            # What `psql`, `server_version` and `version()` show after the
            # version number: `18.7 (PostgreSQL full)`.
            options["extra_version"] = version_label(
                version_label_template,
                flavor = flavor_mod.display_name,
                flavor_name = base_data.flavor,
                option_set = option_set,
                version = version,
                pg_base_version = pg_base_version,
            )

            # Test-enabled sibling options: production options plus the
            # `_TEST_OVERLAY` (tap_tests, ...). `versions.bzl` renders these
            # into the `{version}/{option_set}/test/` build; the production
            # `:tar` keeps `options` untouched. `auto_features` is shared (the
            # overlay only forces specific feature values, not the auto
            # default).
            test_build_options = dict(options)
            test_build_options.update(_TEST_OVERLAY)

            # injection_points is a meson PG17+ option; gate on the catalog's
            # compatibility spec (metadata.build_options.injection_points) so
            # the test variant enables it only where the build accepts it.
            # Enabling it is what makes the regenerated test introspect carry
            # the injection_points module suites and enable_injection_points=yes
            # env faithfully, with no codegen-side override.
            ip_meta = build_options_metadata.get("injection_points")
            ip_spec = ip_meta.get("compatible") if ip_meta else None
            if ip_spec and is_compatible_with(version, ip_spec):
                test_build_options["injection_points"] = "true"

            # What this build actually links. A package the flavor requests
            # because some option set needs it is not this target's unless this
            # target has that option: `barebones` and `minimal` build no JIT,
            # and were shipping libLLVM (and libz3 behind it) regardless.
            targets.append(_BaseSchema.BaseTarget.new(
                hub_name = hub_name,
                version = version,
                option_set = option_set,
                auto_features = auto_features,
                build_options = options,
                test_build_options = test_build_options,
                version_deps = _filter_version_deps(
                    vd,
                    _option_excluded_packages(
                        option_deps,
                        options,
                        auto_features,
                    ),
                ),
                build_system = build_system,
                pg_base_version = pg_base_version,
                extra_sources = per_version_extras,
                exec_properties = exec_properties,
            ))

        entry = _BaseSchema.BaseEntry.new(
            hub_name = hub_name,
            version = version,
            source_repo = source_repo,
            targets = targets,
            versions_deps = vd,
            layered_deps = layered_deps.get(version, {}),
        )
        entries[version] = json.encode(entry)

    return entries

def create_base(
        hub_name,
        base_data,
        pkgs_result,
        archs,
        build_repo = "monogres",
        layered_deps = {},
        version_label_template = DEFAULT_TEMPLATE,
        exec_properties = {}):
    """Create the base hub repo with build targets and introspect data.

    Must be called from a module extension context.

    Args:
        hub_name: Apparent name of the base hub repo (the `tag.name` value).
        base_data: `BaseData` struct from `create_base_src`.
        pkgs_result: `PkgsResult` struct from `create_pkgs()`.
        archs: List of architecture names for per-arch targets.
        build_repo: Build repo name (default "monogres").
        layered_deps: `{version: {entry name: DepsInfo}}` -- the runtime deps of
            the entries this hub's install tree is carved into layers for. The
            base image ships none of them; the uncarved test build needs all of
            them. See `BaseEntry.new`.
        version_label_template: The template of the label each build appends to
            its PostgreSQL version; see `version_label.bzl`.
        exec_properties: The `exec_properties` of every build of this flavor
            (`monoext.exec_properties`); empty asks for nothing.
    """
    flavor = base_data.flavor
    versions_deps = pkgs_result.versions_deps.get(flavor, {})

    entries = _build_entries(
        base_data,
        versions_deps,
        hub_name,
        layered_deps,
        version_label_template = version_label_template,
        exec_properties = exec_properties,
    )

    # `introspect_payload` supplies `option_sets` + the test-introspect attrs;
    # the base hub renders the core/pl/module suites alongside the build
    # targets.
    base_repo(
        name = hub_name,
        archs = list(archs),
        entries = entries,
        default_version = base_data.default_version,
        introspect_repos = base_data.introspect_repos,
        introspect_paths_repos = base_data.introspect_paths_repos,
        pg_src = "@%s" % base_data.source_repo,
        build_repo = build_repo,
        flavor = flavor,
        **introspect_payload(hub_name, base_data, layered_deps = layered_deps)
    )

testing = struct(
    _build_entries = _build_entries,
    _group_metadata = _group_metadata,
    _option_excluded_packages = _option_excluded_packages,
    _filter_version_deps = _filter_version_deps,
)
