"""
What the catalog says about each entry for a reader rather than for the build.

The catalog keeps an `about.json` beside every `repo.json` (description,
licence, homepage, repository, the ref and the README), per version and layered
(see `//monoext:about.bzl`). Nothing here builds from it; it is read once in
module extension context, resolved to a document per version, and handed to the
extensions hub, which re-exposes it from `all.bzl` so a consumer can label what
it ships without reading the catalog itself.
"""

load("//monoext:about.bzl", "about_versions", "contrib_about")

def _read(ctx, label):
    # Watched even while absent, so an `about.json` added later re-evaluates the
    # extension; `ctx.path(...).exists` alone registers no dependency.
    ctx.watch(label)

    if not ctx.path(label).exists:
        return {}

    return about_versions(json.decode(ctx.read(label)))

def _contrib_controls(entry):
    """The control files a contrib entry installs, by name, sorted.

    A contrib entry is named after its directory and the extensions in it after
    their control files, and the two diverge: `spi` installs `autoinc`,
    `insert_username`, `moddatetime` and `refint`; `hstore_plpython` installs
    `hstore_plpython3u`.
    """
    controls = {}
    for files in entry.metadata.get("files", {}).values():
        for path in files:
            if path.startswith("share/extension/") and path.endswith(".control"):
                stem = path[len("share/extension/"):-len(".control")]
                controls[stem] = True

    return sorted(controls)

def read_about(ctx, base, catalog, extensions):
    """Reads the `about.json` of a flavor and of every extension it carries.

    Args:
        ctx: Module extension context.
        base: Label of the flavor's `repo.json`; its `about.json` is beside it.
        catalog: Label of the extensions catalog `index.json`, or `None`.
        extensions: `{name: ExtensionEntry}` from `create_ext_src`.

    Returns:
        A `struct(flavor, extensions, contrib)` of plain dicts, each document
        resolved per version, newest first:
          - `flavor`: `{version: about}`, each less its `contrib` block.
          - `extensions`: `{name: {version: about}}` for the external
            extensions that have one.
          - `contrib`: `{name: {flavor version: about}}` for the contrib
            entries, taken from that flavor version's `contrib` block by
            `contrib_about`: described under the entry's own name, or else under
            the first control file it installs that the block describes, with
            the `control` of every one it installs.
    """
    flavor = {}
    described = {}
    for version, about in _read(ctx, base.relative(":about.json")).items():
        about = dict(about)
        described[version] = about.pop("contrib", {})
        flavor[version] = about

    external = {}
    contrib = {}

    for name in sorted(extensions):
        entry = extensions[name]

        if not entry.is_contrib:
            if catalog:
                about = _read(ctx, catalog.relative(":%s/about.json" % name))
                if about:
                    external[name] = about
            continue

        controls = [name] + _contrib_controls(entry)
        for version, block in described.items():
            about = contrib_about(block, controls)
            if about != None:
                contrib.setdefault(name, {})[version] = about

    return struct(flavor = flavor, extensions = external, contrib = contrib)
