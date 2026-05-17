"""Rule to generate contrib extension repo.json files."""

load("@bazel_lib//lib:diff_test.bzl", "diff_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")

# ---------------------------------------------------------------------------
# gen_contrib (macro + rule) + update_contrib (run)
# ---------------------------------------------------------------------------

def _get_contrib_data(introspections_list, option_set):
    """[INTROSPECTIONS, ...] -> {ext_name: {flavor: {base_v: [paths]}}}"""
    all_contribs = {}

    for introspections in introspections_list:
        for key, introspection in introspections.items():
            base_version, opt_set = key
            if opt_set != option_set:
                continue

            flavor = introspection["flavor"]
            for name, data in introspection["contrib"].items():
                if name not in all_contribs:
                    all_contribs[name] = {}
                if flavor not in all_contribs[name]:
                    all_contribs[name][flavor] = {}
                all_contribs[name][flavor][base_version] = data["paths"]

    return all_contribs

def _gen_contrib_repo_json(versions_data):
    """{flavor: {base_v: [paths]}} -> rendered repo.json string"""
    sorted_flavors = sorted(versions_data.keys())

    repo_json = {
        "kind": "contrib",
        "metadata": {
            "files": {
                f: {
                    bv: versions_data[f][bv]
                    for bv in sorted(versions_data[f].keys())
                }
                for f in sorted_flavors
            },
        },
        "version": 1,
        "versions": {
            f: sorted(versions_data[f].keys())
            for f in sorted_flavors
        },
    }

    return json.encode_indent(repo_json, indent = "  ")

def _gen_contrib_impl(ctx):
    contribs = json.decode(ctx.attr.contribs_json)
    outputs = []

    for name in sorted(contribs):
        repo_json = "%s/%s/repo.json" % (ctx.attr.name, name)
        content = _gen_contrib_repo_json(contribs[name])

        out = ctx.actions.declare_file(repo_json)
        ctx.actions.write(out, "%s\n" % content, is_executable = False)
        outputs.append(out)

    return [DefaultInfo(files = depset(outputs))]

_gen_contrib = rule(
    implementation = _gen_contrib_impl,
    attrs = {
        "contribs_json": attr.string(
            mandatory = True,
            doc = "JSON-encoded {ext_name: {flavor: {base_v: [paths]}}} contrib data",
        ),
    },
)

def gen_contrib(name, introspections, option_set = "full", srcs = None):
    """Generate contrib extension repo.json files.

    Args:
        name: rule target name.
        introspections: list of INTROSPECTIONS dicts (one per base flavor, from
            @{hub}//:introspect.bzl). Each entry's introspection["flavor"]
            identifies the flavor, so no caller-side flavor keys are needed.
        option_set: option set to filter by (default "full").
        srcs: the committed `contrib/*/repo.json` files. Given, the macro adds
            `<name>_test`, which fails when they differ from the generated ones.
    """
    contribs = _get_contrib_data(introspections, option_set)
    _gen_contrib(name = name, contribs_json = json.encode(contribs))
    if srcs != None:
        _gen_contrib_tests(name, sorted(contribs), srcs)

def _contrib_file_impl(ctx):
    suffix = "/%s/%s" % (ctx.attr.src.label.name, ctx.attr.path)
    for f in ctx.files.src:
        if f.short_path.endswith(suffix):
            return [DefaultInfo(files = depset([f]))]
    fail("%s generates no %s" % (ctx.attr.src.label, ctx.attr.path))

_contrib_file = rule(
    implementation = _contrib_file_impl,
    doc = "One file of a `gen_contrib` target's output, for its diff test.",
    attrs = dict(
        src = attr.label(mandatory = True, doc = "The `gen_contrib` target"),
        path = attr.string(mandatory = True, doc = "`<name>/repo.json`"),
    ),
)

def _gen_contrib_tests(name, names, srcs):
    """Declares `<name>_test`, the diff tests of the committed contrib files.

    It holds one diff test per contrib, and one of the contrib names, which
    fails when a generated file is missing from `srcs` or a committed one is no
    longer generated.

    Args:
        name: the `gen_contrib` target's name.
        names: the generated contrib names, sorted.
        srcs: the committed `contrib/<name>/repo.json` files.
    """
    committed = {src.split("/")[-2]: src for src in srcs}
    message = "contrib/ is stale: bazel run //%s:update_contrib" % (
        native.package_name()
    )
    tests = []
    for contrib in names:
        if contrib not in committed:
            continue
        _contrib_file(
            name = "%s_%s" % (name, contrib),
            src = ":" + name,
            path = contrib + "/repo.json",
        )
        diff_test(
            name = "%s_%s_test" % (name, contrib),
            failure_message = message,
            file1 = ":%s_%s" % (name, contrib),
            file2 = committed[contrib],
        )
        tests.append(":%s_%s_test" % (name, contrib))

    write_file(
        name = name + "_names",
        out = name + "_names.txt",
        content = names + [""],
    )
    write_file(
        name = name + "_srcs",
        out = name + "_srcs.txt",
        content = sorted(committed) + [""],
    )
    diff_test(
        name = name + "_names_test",
        failure_message = message + ", and delete what it no longer writes",
        file1 = ":%s_names" % name,
        file2 = ":%s_srcs" % name,
    )
    native.test_suite(
        name = name + "_test",
        tests = tests + [":%s_names_test" % name],
    )

def _update_contrib_impl(ctx):
    script = ctx.actions.declare_file(ctx.attr.name + ".sh")

    # $BUILD_WORKSPACE_DIRECTORY is set by `bazel run`
    commands = [
        "#!/usr/bin/env bash",
        "set -euo pipefail",
        'dest="${BUILD_WORKSPACE_DIRECTORY}/%s"' % ctx.attr.dest,
        'echo "Updating ${dest} ..."',
    ]

    for f in ctx.files.srcs:
        # f.short_path is like
        # "catalog/extensions/gen_contrib/pgcrypto/repo.json" we want
        # "pgcrypto/repo.json" (relative to gen target)
        rel = "/".join(f.short_path.split("/")[3:])
        commands.append('mkdir -p "${dest}/%s"' % rel.rsplit("/", 1)[0])

        # --no-preserve=mode: Bazel marks all outputs executable; drop that so
        # copied files get default (0644) permissions.
        commands.append(
            'cp --no-preserve=mode "%s" "${dest}/%s"' % (f.short_path, rel),
        )

    commands.append(
        'echo "Done: $(ls "${dest}" | wc -l) contrib extensions"',
    )

    ctx.actions.write(script, "\n".join(commands), is_executable = True)

    runfiles = ctx.runfiles(files = ctx.files.srcs)

    return [DefaultInfo(executable = script, runfiles = runfiles)]

update_contrib = rule(
    implementation = _update_contrib_impl,
    executable = True,
    attrs = dict(
        srcs = attr.label_list(
            mandatory = True,
            allow_files = True,
            doc = "Generated contrib repo.json files",
        ),
        dest = attr.string(
            mandatory = True,
            doc = "Workspace-relative destination directory",
        ),
    ),
)
