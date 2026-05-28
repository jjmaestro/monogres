# `//toolchains/python`

A Bazel toolchain for the Python interpreter that Postgres's build runs. It
wraps Debian's python3 from `@python_sysroot`, which `MODULE.bazel` declares
with `sysroots.apt(...)` from `@sysroots//:extension.bzl`, like
`//toolchains/perl`.

## Why the interpreter comes from Debian

A Postgres build depends on Python twice, and the two versions must match:

- The build-time interpreter. meson resolves `find_program('python3')` and
  runs `import('python').find_installation(python.path())` to configure
  plpython. Postgres's build scripts run under it too.
- The runtime ABI target. plpython links `libpython`, so the per-PG sysroot's
  `libpython` and `python-<ver>-embed.pc` must have the interpreter's
  MAJOR.MINOR.

A relocatable interpreter, such as rules_python's python-build-standalone,
doesn't follow the Debian release. After a release bump, meson would configure
plpython against the wrong version: it looks for `python-3.11-embed.pc` while
the sysroot ships 3.13. `@python_sysroot` comes from the release profile's apt
snapshot, so the two versions agree.

monoext's Postgres build (`monoext/private/base/pg_build.bzl`) runs meson with
this interpreter, through `PYTHON` and `PATH`. rules_python's
`@python_3_11` interpreter runs rules_foreign_cc's meson `py_binary`.

The autoconf+make path (`monoext/private/base/pg_build_make.bzl`) runs
`./configure` with `@python_3_11` instead. A `sitecustomize.py` shim fixes its
sysconfig paths and answers plpython's `libpython` probes from the sysroot's
Debian python.

## Layout

- `debian<version>.json`: the apt package manifest (`python3`, `python3-dev`),
  one per Debian release.
- `python_toolchain.bzl`: `python_toolchain` (the generic `sysroot_tool`), the
  `current_python_toolchain` resolver, and the `python_toolchains()` macro.
  `PYTHON_VERSION` is the release profile's `python_version`.
- `locks/python_sysroot.lock`: the resolved apt closure.

`//toolchains/perl/README.md` describes the shared `sysroot_tool` shape.
