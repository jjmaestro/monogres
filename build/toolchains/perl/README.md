# Perl toolchain

A Bazel toolchain for the Perl interpreter that Postgres's build runs. It wraps
Debian's perl from `@perl_sysroot`, which `MODULE.bazel` declares with
`sysroots.apt(...)` from `@sysroots//:extension.bzl`.

## Why the interpreter comes from Debian

plperl's build turns the running interpreter's opcodes into C, and that C must
compile against the `perl.h` that plperl links. `plperl_opmask.pl` writes the
interpreter's opcodes by name into `plperl_opmask.h`. Perl 5.38 adds
`OP_PADSV_STORE`, which the 5.36 `perl.h` of Debian 12 doesn't declare, so a
5.38 interpreter breaks that compile. The interpreter therefore comes from the
same Debian release and apt snapshot as the `libperl` it builds against.

## What the toolchain provides

- `:toolchain_type`, with one toolchain per arch (`:perl_amd64` and
  `:perl_arm64`), registered in `MODULE.bazel`.
- `:perl`, the interpreter for the target CPU.
- `:current_perl_toolchain`, which resolves the toolchain and sets two make
  variables: `$(PERL)`, the interpreter, and `$(PERL_MULTIARCH)`, its Debian
  multiarch tuple, such as `x86_64-linux-gnu`.
- `:sysroot` and `:sysroot_tar`, the whole `@perl_sysroot` tree for the target
  CPU, as files or as one tar.

`PERL_VERSION` in `perl_toolchain.bzl` is the release profile's
`perl_version`.

## Consumers

monoext's Postgres build (`monoext/private/base/pg_build.bzl`) runs meson with
this interpreter, and sets three variables for it:

- `PATH` starts with the interpreter's `usr/bin`, so meson's
  `find_program('perl')` finds it.
- `PERL5LIB` lists the interpreter's module dirs, because Debian built perl
  with host paths that the sandbox doesn't have. It also lists
  `usr/share/perl5`, Debian's vendor dir, which holds `IPC::Run`.
- `PERL5OPT` loads `Config_overrides.pm` when a per-PG sysroot is in scope. It
  points `%Config` at that sysroot's `libperl-dev`, and at this toolchain's
  `ExtUtils/typemap`.

plperl links against the per-PG sysroot's `libperl-dev`, not this toolchain's.
Both come from the same release and `apt_snapshot`, so the interpreter and the
linked `libperl` have the same version.

## Packages

Each Debian release has a manifest, `debian<version>.json`. `RELEASE` in
`MODULE.bazel` picks one, and the lock pins its closure. Both manifests list
the same four packages, with the release's `libperl`: `libperl5.36` for Debian
12 and `libperl5.40` for Debian 13.

Active: Debian 13 (perl 5.40).

`perl-base` is the interpreter and its core modules, such as `Config` and
`Opcode`. `libperl-dev` has `perl.h` and the `libperl.so` link, and
`libperl<ver>` the shared library. `libipc-run-perl` provides `IPC::Run`, which
Postgres's TAP tests use.

## Layout

```text
toolchains/perl/
├── BUILD.bazel           # the toolchain type, toolchains and aliases
├── README.md
├── debian12.json         # Debian 12 package manifest
├── debian13.json         # Debian 13 package manifest
├── perl_toolchain.bzl    # perl_toolchains() and current_perl_toolchain
└── locks/
    ├── BUILD.bazel
    └── perl_sysroot.lock # the active release's resolved closure
```

## Regenerating the lock

Run this after a change to a manifest or to the release's apt snapshot:

```sh
bazel run @perl_sysroot//debian/13/lock:update
```

It rewrites `locks/perl_sysroot.lock`.
