# `antlr_jar`: the ANTLR4 Java tool jar

A self-contained Bazel module that exposes the ANTLR4 Java tool jar
(`antlr-<version>-complete.jar`) as `@antlr_jar//:jar`. The tool generates
parsers from `.g4` grammars.

The Babelfish make build (`monoext/private/base/pg_build_make.bzl`) uses it.
`babelfishpg_tsql`'s CMake project embeds an ANTLR jar, and the build replaces
it with this one, so the generated parsers match the C++ runtime's version.

## Why a module of its own

The ANTLR4 C++ runtime is on the Bazel Central Registry as
[`antlr4-cpp-runtime`](https://registry.bazel.build/modules/antlr4-cpp-runtime),
but the Java tool jar isn't. `antlr.bzl` downloads the jar with `http_file`,
pinned by sha256, from `www.antlr.org` or its GitHub mirror. A consumer
depends on `@antlr_jar//:jar` instead of repeating that `http_file`.
`build/MODULE.bazel` and `build/examples/MODULE.bazel` take the module from
its local path.

The module has no monogres dependencies. Its `MODULE.bazel` pins only Bazel
Central Registry modules, so `MODULE.bazel`, `BUILD.bazel` and `antlr.bzl`
can go to the registry unchanged.

## Updating the version

1. Set `_ANTLR_VERSION` in `antlr.bzl`.
2. Set `_ANTLR_JAR_SHA256` to the new jar's checksum:

   ```sh
   curl -fsSL https://www.antlr.org/download/antlr-<NEW_VERSION>-complete.jar \
       | sha256sum
   ```
