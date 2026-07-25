# Catalog

The catalog is data, not code. Never hand-edit a generated file: change its
input, then regenerate it. `README.md` documents the layout and the `repo.json`
schema.

<!-- markdownlint-capture -->
<!-- markdownlint-disable MD013 -->
| Generated | Input | Regenerate with |
| --- | --- | --- |
| `locks/<hub>_pkgs.lock` | `deps`, the apt snapshot | `bazel run @<hub>_pkgs//deb/lock:update` |
| `<flavor>/introspect/*.json` | the build | `bazel run //tools:gen_<hub>_introspect_jsons` (slow) |
| `extensions/contrib/` | the `full` introspects | `bazel run //catalog/extensions:update_contrib` |
| `extensions/index.json` | every `repo.json` | `bazel run //catalog/extensions:update_index` |
| `extensions/<name>/introspect/*.json` | the extension's build | `bazel run //catalog/extensions:update_ext_introspect` |
<!-- markdownlint-restore -->

- Run `bazel` from `build/`, in the dev container. Regenerate in table order.
  `<hub>` is the flavor's hub name in `build/MODULE.bazel`.
- The introspect generators build every version and option set.
- Introspect JSONs are sanitized (`<BAZEL-BUILD>`, `<PG_VERSION>`, ...). Keep
  them whole: their consumers resolve the placeholders.
- Every other `repo.json` is hand-written, and its key order carries meaning.
  prek formats JSON: hand-written files keep their key order; `index.json`,
  `contrib/` and `metadata/` get sorted keys.
- `extensions/<name>/metadata/<version>/` holds the version's `.control` as
  `control.json`, and its `META.json` if the archive ships one. Add and remove
  it with the version.
- Source patches go in the flavor's or extension's `patches/`, named
  `NNNN-<version>-<description>.patch`, and `metadata.patches` lists them with
  a version spec.
- A failing upstream test gets a source patch or a `test_overrides` entry,
  never a checked-in expected output.
- Commit regenerated data with the change that makes it stale. A regeneration
  on its own is a `chore(catalog)` commit.
- `bazel test //catalog/extensions/...` fails when `index.json` or `contrib/`
  is stale.
- The `introspect-coverage` hook checks the introspect JSONs against each
  flavor's `repo.json`.
