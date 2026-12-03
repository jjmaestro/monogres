"""
# `monoext`: Monogres module extension

This is the single module extension that downstream users need to bring the
monogres-managed repos into scope:

```starlark
monoext.monogres(
    name = "pg",
    base = "//catalog/postgres:repo.json",
    extensions = "//catalog/extensions:index.json",  # optional
    deb_lock = "//catalog/locks:pg_pkgs.lock",       # optional
)
```

The `name` attribute drives all derived repo names:
  - `@{name}`: base hub repo for one flavor (postgres, ivorysql, openhalo or
    babelfish).
  - `@{name}_ext`: extensions hub repo (only when `extensions` is set).
  - `@{name}_pkgs`: shared package dependency pool.

Internal repos:
  - `@{name}_src`: base source index repo (lazy per-version downloads).
  - `@{name}_src-{v}`: per-version base source (download_archives
    convention).
  - `@{name}_introspect--{v}`: per-version introspect repo (lazy).
  - `@{name}_ext_src--{ext}`: per-extension source repo (lazy).
  - `@{name}_pkgs_deb`: internal deb_translate_lock repo.
"""

load("@sysroots//common:tag_key.bzl", "tag_key")
load("//monoext/private:about.bzl", "read_about")
load("//monoext/private:base.bzl", "create_base", "create_base_src")
load("//monoext/private:ext.bzl", "create_ext", "create_ext_src")
load("//monoext/private:pkgs.bzl", "create_pkgs")
load("//monoext/private:repo_names.bzl", "repo_names")
load("//monoext/private/apt:apt_lock.bzl", "SNAPSHOT", _AptLock = "apt_lock")
load("//monoext/private/base/build_options:version_label.bzl", "DEFAULT_TEMPLATE")
load("//platforms:targets.bzl", "ARCHS")

def _layered_deps(ext_data, pkgs_result):
    """The runtime deps of the entries carved out of the base install tree.

    An entry built inside the flavor's own tree ships as a layer composed onto
    the base image, so whatever it needs from the distro is its own: the base
    image carries none of it. That makes one table serve two readers that would
    otherwise drift -- the layer, which stages these packages, and the regress
    harness, which runs against the *uncarved* `:tar.test` and so needs every
    one of them back.

    Args:
        ext_data: `ExtData` from `create_ext_src`.
        pkgs_result: `PkgsResult` from `create_pkgs`; a contrib group is keyed
            by the entry's name and its versions are the base flavor's.

    Returns:
        `{base version: {entry name: DepsInfo}}`, holding only the entries that
        need something from the distro -- the procedural languages, today.
    """
    layered = {}

    for name, entry in ext_data.extensions.items():
        if not entry.is_contrib:
            continue

        for version, vd in pkgs_result.versions_deps.get(name, {}).items():
            if not vd.runtime or not vd.runtime.packages:
                continue
            layered.setdefault(version, {})[name] = vd.runtime

    return layered

def create_monogres(
        ctx,
        name,
        base,
        extensions = None,
        deb_lock = None,
        build_repo = "monogres",
        crates_declared = None,
        data_declared = None,
        version_label_template = DEFAULT_TEMPLATE):
    """Creates the full monogres repo ecosystem.

    This is the public API for creating monogres-managed repos. It can be called
    directly from another module extension's implementation (since Bazel doesn't
    allow module extensions to call other module extensions).

    Args:
        ctx: Module extension context.
        name: Hub name prefix (e.g. `"pg"`). Drives all derived repo
            names: `@{name}`, `@{name}_pkgs`, `@{name}_ext`, plus internal repos
                `@{name}_src`, `@{name}_introspect--{v}`, etc.
        base: Label of the flavor's `repo.json` (postgres, ivorysql, openhalo or
            babelfish).
        extensions: Label of the extensions catalog `index.json` (optional).
        deb_lock: Label of the deb lockfile (optional). When set, skips live
            Debian package resolution. See `//monoext/private/apt:apt_lock.bzl`.
        build_repo: Repo containing build rules (default `"monogres"`).
        crates_declared: The crate pool's `{repo_name: struct(sha256, crates)}`,
            mutated in place. The pool hangs off no hub, so a caller that
            creates several hubs passes ONE dict and they share it. A fresh dict
            when omitted.
        data_declared: The build data repos' `{repo_name: files}`, mutated in
            place and shared the same way, for the same reason.
        version_label_template: The template of the label each PostgreSQL build
            appends to its version (`psql (18.7 (PostgreSQL full))`). See
            `version_label.bzl`.

    Returns:
        List of created repo names (for `root_module_direct_deps`).
    """
    pkgs_name = repo_names.pkgs_hub(name)
    ext_name = repo_names.ext_hub(name)

    # 1. base sources: @{name}_src, @{name}_introspect--{v}
    base_data = create_base_src(ctx, name, base)

    # 2. extension sources (+ catalog read): @{name}_ext_src--{ext}
    ext_data = create_ext_src(
        ctx,
        ext_name,
        extensions,
        base_flavor = base_data.flavor,
        crates_declared = crates_declared,
        data_declared = data_declared,
    )

    package_groups = [base_data.pkgs_group] + list(ext_data.pkgs_groups)

    # 3. read + validate lockfile (if provided)
    lock = None
    if deb_lock:
        lock = _AptLock.decode(ctx.read(deb_lock))

        # Only what the lock was resolved against is checked here: its snapshot
        # and archs. Whether it was resolved for the right packages is
        # `apt_pkgs`' call to `requested_mismatch`, which sees the release- and
        # spec-filtered groups. Those include LLVM_PREREQS, the compile-time
        # floor `create_pkgs` adds to every buildtime hub.
        error = _AptLock.validate(
            lock,
            snapshot = SNAPSHOT,
            archs = list(ARCHS),
        )
        if error:
            # buildifier: disable=print
            print((
                "WARNING: apt lockfile for '%s' is stale (%s). " +
                "Falling back to live resolution.\n" +
                "Regenerate with: bazel run @%s//deb/lock:update"
            ) % (pkgs_name, error, pkgs_name))
            lock = None

    # 4. shared deps pool: @{name}_pkgs
    pkgs_result = create_pkgs(ctx, pkgs_name, package_groups, lock = lock)

    layered_deps = _layered_deps(ext_data, pkgs_result)

    # 5. base hub: @{name}. Renders the build targets AND the core/pl/module
    # test introspect (one sh_test per (version x option_set x suite) under
    # `<v>/<opt>/tests/`).
    create_base(
        hub_name = name,
        base_data = base_data,
        pkgs_result = pkgs_result,
        archs = ARCHS,
        build_repo = build_repo,
        layered_deps = layered_deps,
        version_label_template = version_label_template,
    )

    repos = [name, pkgs_name]

    # 6. extensions hub: @{name}_ext (if extensions set). Renders the extension
    # builds AND the contrib test introspect (`contrib/<name>/<v>/tests`). Runs
    # after create_base so the install + source trees the contrib suites depend
    # on exist.
    if extensions:
        create_ext(
            hub_name = ext_name,
            about = read_about(ctx, base, extensions, ext_data.extensions),
            extensions = ext_data.extensions,
            pkgs_result = pkgs_result,
            catalog = extensions,
            base_versions = base_data.versions,
            base_hub_name = name,
            base_flavor = base_data.flavor,
            base_data = base_data,
            archs = ARCHS,
            pgrx_crates = ext_data.pgrx_crates,
            build_repo = build_repo,
            layered_deps = layered_deps,
        )
        repos.append(ext_name)

    return repos

def _version_label_template(ctx):
    """The `version_label` template: the root module's, else monogres's.

    One for every hub, because the hubs of one module graph are declared by
    different modules -- monogres declares `ivory`, `openhalo` and `babelfish`
    itself -- and a product built on monogres labels all of them. So it is not
    an attribute of the `monogres` tag: it would have to be the same on every
    module's tag of the same name, which a dependency cannot know.
    """
    template = None
    for module in ctx.modules:
        tags = module.tags.version_label
        if len(tags) > 1:
            fail("module %r: at most one monoext.version_label" % module.name)
        if tags and module.is_root:
            return tags[0].template
        if tags and template == None:
            template = tags[0].template
    return template if template != None else DEFAULT_TEMPLATE

def _monoext_impl(ctx):
    direct_deps = []
    seen = {}
    version_label_template = _version_label_template(ctx)

    # The crate pool, shared by every hub this evaluation creates: a crate
    # release is the same artifact whichever flavor pins it. The build data
    # repos hang off no hub for the same reason.
    crates_declared = {}
    data_declared = {}

    for module in ctx.modules:
        for tag in module.tags.monogres:
            key = tag_key(tag, exclude = ["name", "deb_lock"])
            prev = seen.get(tag.name)

            if prev:
                if prev.key != key:
                    msg = (
                        "Monogres name %r conflict: %r and %r " +
                        "declared with different values"
                    )
                    fail(msg % (tag.name, prev.module, module.name))

                continue

            seen[tag.name] = struct(key = key, module = module.name)

            direct_deps += create_monogres(
                ctx = ctx,
                name = tag.name,
                base = tag.base,
                extensions = tag.extensions,
                deb_lock = tag.deb_lock,
                build_repo = tag.build_repo,
                crates_declared = crates_declared,
                data_declared = data_declared,
                version_label_template = version_label_template,
            )

    return ctx.extension_metadata(
        reproducible = True,
        root_module_direct_deps = sorted(direct_deps),
        root_module_direct_dev_deps = [],
    )

_monogres_tag = tag_class(
    attrs = dict(
        name = attr.string(mandatory = True),
        base = attr.label(mandatory = True),
        extensions = attr.label(),
        deb_lock = attr.label(),
        build_repo = attr.string(default = "monogres"),
    ),
)

_version_label_tag = tag_class(
    doc = """The label every PostgreSQL build appends to its version.

    What `psql` prints on connecting, `SHOW server_version` and `version()`
    report after the number: `18.7 (PostgreSQL full)` by default. A
    `str.format` template with `{flavor}`, `{flavor_name}`, `{option_set}`,
    `{version}` and `{pg_base_version}`; see `//monoext/private/base/build_options:version_label.bzl`.
    The root module's wins, e.g.

        monoext.version_label(template = " ({flavor} {option_set}, Acme)")
    """,
    attrs = dict(
        template = attr.string(mandatory = True),
    ),
)

monoext = module_extension(
    implementation = _monoext_impl,
    tag_classes = dict(
        monogres = _monogres_tag,
        version_label = _version_label_tag,
    ),
)
