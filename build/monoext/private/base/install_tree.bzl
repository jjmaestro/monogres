"""`pg_install_tree`: lay a Postgres install tree out as one tree artifact.

The meson build uses it to carve the runtime `:tar` out of the SDK `:tar.dev`:
it copies the `:tar.dev` tree and removes the dev-only paths (headers, PGXS,
pkg-config files, static archives).

The tree holds real files, not symlinks. Postgres relocates at run time from its
own executable path (`find_my_exec` follows every symlink), so a symlinked
`bin/postgres` would find its share and lib dirs outside the tree.

The copy runs as one `run_shell` action, driven by a written manifest so it
scales to a whole tree without a giant command line.
"""

# One hermetic copy action lays the whole tree out from a manifest. Each line is
# tab-separated `<kind>\t<a>\t<b>`: `F` copies the real file at exec-relative
# path <a> to tree-relative <b>; `L` makes the relative symlink <a> -> <b>
# inside the tree (libpq's soname / dev links). `cp -L` dereferences so the tree
# holds real content even when Bazel stages an input as a symlink.
#
# An optional `base` tree is laid down first (`cp -a`, preserving the base's own
# real files and within-tree symlinks), then this tree's manifest overlays it.
#
# An optional `exclude` list then carves paths back out of the composed tree
# (shell-globbed `rm -rf`), so a runtime subset can be derived from a full base:
# `:tar` drops the dev-only paths (headers, pgxs, pkg-config, static archives)
# the meson `:tar.dev` keeps.
#
# `exclude_paths` carves the same way but from a manifest of literal paths, for
# the carve no glob can express: contrib and the procedural languages install
# into `lib/` and `share/extension/` right beside the backend's own modules and
# plpgsql, so the only thing separating them is the introspection's per-file
# attribution. Emptied parent directories are walked back off the tree too --
# `share/doc/extension/` holds nothing but contrib, and an empty directory in
# the runtime still says the extension is there.
_INSTALL_CMD = """\
set -eu
mkdir -p "{out}"
if [ -n "{base}" ]; then
    cp -a "{base}/." "{out}/"
    chmod -R u+w "{out}"
fi
{excludes}
if [ -n "{exclude_manifest}" ]; then
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        rm -rf "{out}/$path"
        dir="$(dirname "$path")"
        while [ "$dir" != "." ] && rmdir "{out}/$dir" 2>/dev/null; do
            dir="$(dirname "$dir")"
        done
    done < "{exclude_manifest}"
fi
while IFS="$(printf '\\t')" read -r kind a b; do
    case "$kind" in
        F)
            mkdir -p "{out}/$(dirname "$b")"
            cp -L "$a" "{out}/$b"
            ;;
        L)
            mkdir -p "{out}/$(dirname "$a")"
            ln -s "$b" "{out}/$a"
            ;;
    esac
done < "{manifest}"
"""

def _pg_install_tree_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)

    inputs = []
    base_path = ""
    if ctx.attr.base:
        base_files = ctx.files.base
        if len(base_files) != 1:
            fail(
                "pg_install_tree: base must provide exactly one tree, got %d" % len(base_files),
            )
        base_path = base_files[0].path
        inputs.append(base_files[0])

    if (ctx.attr.exclude or ctx.attr.exclude_paths) and not ctx.attr.base:
        fail("pg_install_tree: exclude requires base (it carves the base tree)")
    exclude_cmd = ""
    if ctx.attr.exclude:
        # Carve a runtime subset from the copied base: drop the dev-only paths
        # (shell-globbed, e.g. lib/*.a) so :tar stays runtime while :tar.dev
        # keeps them.
        exclude_cmd = '(cd "%s" && rm -rf %s)' % (out.path, " ".join(
            ctx.attr.exclude,
        ))

    # Written to a file rather than interpolated: this list runs to hundreds of
    # paths (all of contrib, every non-shipped PL), and they are literal, so
    # they must not reach the shell as an unquoted word list the way the globs
    # above deliberately do.
    exclude_manifest = None
    if ctx.attr.exclude_paths:
        exclude_manifest = ctx.actions.declare_file(
            ctx.label.name + ".excludes",
        )
        ctx.actions.write(
            exclude_manifest,
            "\n".join(ctx.attr.exclude_paths) + "\n",
        )

    lines = []
    for target, dest in ctx.attr.files.items():
        srcs = target.files.to_list()
        if len(srcs) != 1:
            fail("pg_install_tree: %s must provide exactly one file, got %d" % (
                target.label,
                len(srcs),
            ))
        f = srcs[0]
        inputs.append(f)
        lines.append("F\t%s\t%s" % (f.path, dest))
    for target, dest_dir in ctx.attr.subdir_files.items():
        for f in target.files.to_list():
            inputs.append(f)
            lines.append("F\t%s\t%s/%s" % (f.path, dest_dir, f.basename))
    for target, spec in ctx.attr.tree_files.items():
        marker, dest_prefix = spec.split("::", 1)
        for f in target.files.to_list():
            idx = f.path.find(marker)
            if idx < 0:
                fail("pg_install_tree: marker %r not in %s" % (marker, f.path))
            inputs.append(f)
            lines.append(
                "F\t%s\t%s/%s" % (f.path, dest_prefix, f.path[idx + len(
                    marker,
                ):]),
            )
    for link, target_path in ctx.attr.symlinks.items():
        lines.append("L\t%s\t%s" % (link, target_path))

    manifest = ctx.actions.declare_file(ctx.label.name + ".manifest")
    ctx.actions.write(manifest, "\n".join(lines) + "\n")

    ctx.actions.run_shell(
        inputs = inputs + [manifest] + (
            [exclude_manifest] if exclude_manifest else []
        ),
        outputs = [out],
        command = _INSTALL_CMD.format(
            out = out.path,
            manifest = manifest.path,
            base = base_path,
            excludes = exclude_cmd,
            exclude_manifest = exclude_manifest.path if exclude_manifest else "",
        ),
        mnemonic = "PgInstallTree",
        progress_message = "Assembling PG install tree %{output}",
    )

    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(gen_dir = depset([out])),
    ]

pg_install_tree = rule(
    implementation = _pg_install_tree_impl,
    doc = "Lay artifacts out as real files at their install-relative paths " +
          "(bin/ lib/ share/ ...) in one tree artifact, the native Postgres " +
          "install tree.",
    attrs = {
        "base": attr.label(
            allow_files = True,
            doc = "Optional base tree laid down first (cp -a, preserving its " +
                  "files + symlinks) before this tree's files overlay it.",
        ),
        "exclude": attr.string_list(
            doc = "Relative path globs removed from the composed tree after the " +
                  "base is laid down, deriving a runtime subset from a full base " +
                  "(drop headers / pgxs / pkg-config / static archives). " +
                  "Requires base; shell-globbed (e.g. lib/*.a).",
        ),
        "exclude_paths": attr.string_list(
            doc = "Literal relative paths removed from the composed tree, and " +
                  "the parent directories that empties. For the carve no glob " +
                  "can express (contrib and the non-shipped procedural " +
                  "languages, which install beside the backend's own files); " +
                  "the paths come from the introspection. Requires base.",
        ),
        "files": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "Map of single-file artifact -> install-relative path.",
        ),
        "subdir_files": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "Map of a multi-file target (a glob filegroup) -> dest dir; " +
                  "each file installs to <dest dir>/<basename>.",
        ),
        "symlinks": attr.string_dict(
            doc = "Map of install-relative symlink path -> (relative) target.",
        ),
        "tree_files": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "Map of a multi-file target -> 'MARKER::DEST': each file " +
                  "installs to DEST/<path after the first MARKER in its source " +
                  "path>, keeping the nesting that subdir_files flattens.",
        ),
    },
)
