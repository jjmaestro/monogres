#!/bin/bash
# shellcheck disable=SC2154,SC2250,SC2292,SC2249,SC2312
# Populate the hermetic test chroot with a runtime library closure assembled
# from sysroot tars. The extract / multiarch / chroot-symlink mechanics are
# shared with the build-time setup via `base/sysroot_lib.sh` (sourced); this
# script layers the multi-tar closure + the chroot/ldpath/run modes on top.
#
# The hermetic-linux sandbox starts each action from an empty chroot whose
# bind-mount manifest is loader-only for general binaries (the ELF loader comes
# from --config=host-<arch>). A dynamic glibc binary therefore finds no libc and
# no NEEDED .so until this script symlinks a sysroot's multiarch libraries into
# the chroot's standard /lib/<triplet> + /usr/lib/<triplet> paths, where ld.so's
# default search resolves them with no LD_LIBRARY_PATH. The chroot root is
# writable at action time (the build's sysroot_setup.sh relies on the same).
#
# Any other executor -- a remote worker, an un-sandboxed or processwrapper run --
# runs the action on a root with its own loader and glibc, which the action
# cannot write. There the closure is reached through LD_LIBRARY_PATH instead,
# and glibc stays the root's (see `link_ldpath_libs`).
#
# Usage:
#   closure_setup.sh <lib> <bsdtar> <staging_dir> <tar> [<tar> ...] [--mode auto|chroot|ldpath|run]
#
#   <lib>          sysroot_lib.sh, sourced (cross-package from base/, so the
#                  harness passes its resolved path in)
#   <bsdtar>       static bsdtar (runs before any libc is present)
#   <staging_dir>  where the tars are extracted (e.g. "$TEST_TMPDIR/closure")
#   <tar>...       sysroot tars, applied in order (later wins on overlap):
#                  the runtime closure first (it carries glibc), then any
#                  test-only closure.
#   --mode         auto (default, or $CLOSURE_MODE): chroot when the action root
#                  carries no C library (`host_has_libc`), ldpath otherwise.
#                  chroot: the hermetic sandbox, where ld.so's default search
#                  must resolve from the chroot's /lib/<triplet>, so symlink the
#                  closure libs there. ldpath: a root with its own glibc, not the
#                  action's to write; symlink the closure libs but glibc's into
#                  <staging_dir>/.ldpath, for the caller's LD_LIBRARY_PATH. run:
#                  the un-sandboxed `bazel run` lane (interactive psql), which
#                  reaches the extracted closure through LD_LIBRARY_PATH itself;
#                  extract only.
#
# Prints `<multiarch triplet> <mode>` on stdout, the mode as resolved.
set -euo pipefail

if [ "$#" -lt 4 ]; then
  echo "usage: $0 <lib> <bsdtar> <staging_dir> <tar> [<tar> ...] [--mode chroot|run]" >&2
  exit 2
fi

# Shared extract / multiarch / chroot-symlink mechanics. sysroot_lib.sh lives in
# base/ (cross-package), so the harness passes its resolved path in as $1.
# shellcheck disable=SC1091 source=../base/sysroot_lib.sh
. "$1"
shift

# The test-only lane of the shared mechanics: kept here, not in sysroot_lib.sh,
# which every build sources, so a change to it reruns no build.

# host_has_libc <multiarch>
# Whether the action's own root carries a C library for <multiarch>, in either
# standard lib dir. The empty hermetic chroot does not (its bind-mount manifest
# is loader-only), so the closure must supply glibc there; any other executor
# (a remote worker's container, an un-sandboxed or processwrapper run) runs on
# a root with its own glibc, paired with the loader the kernel picks from each
# binary's PT_INTERP, and that root is not the action's to write.
host_has_libc() {
    [ -e "/lib/$1/libc.so.6" ] || [ -e "/usr/lib/$1/libc.so.6" ]
}

# GLIBC_SONAMES: the libraries glibc itself ships. They must match the ELF
# loader that runs a binary, so a closure loaded through LD_LIBRARY_PATH on a
# root with its own loader leaves them out and the root's own are used.
GLIBC_SONAMES="ld-linux-*.so.* libc.so.6 libm.so.6 libmvec.so.1 libpthread.so.0
libdl.so.2 librt.so.1 libresolv.so.2 libutil.so.1 libanl.so.1 libnss_*.so.2
libBrokenLocale.so.1 libthread_db.so.1 libc_malloc_debug.so.0"

# link_ldpath_libs <root> <multiarch> <dest>
# Symlink <root>'s libs into the one directory <dest>, for LD_LIBRARY_PATH, when
# the action root cannot be written: the same three bridges as
# `symlink_chroot_libs` (sysroot_lib.sh), all into <dest>, then without glibc's own libraries
# (GLIBC_SONAMES), which come from the root, beside its loader.
link_ldpath_libs() {
    _root=$1
    _multiarch=$2
    _dest=$3

    for _dir in "$_root/lib/$_multiarch" "$_root/usr/lib/$_multiarch"; do
        [ -d "$_dir" ] || continue
        _bridge_libs "$_dest" files "$_dir"/*
        _bridge_libs "$_dest" files "$_dir"/*/lib*.so.*
    done
    for _dir in "$_root/lib" "$_root/usr/lib"; do
        _bridge_libs "$_dest" files "$_dir"/*.so*
    done

    for _soname in $GLIBC_SONAMES; do
        # shellcheck disable=SC2086 # soname patterns are globbed on purpose
        rm -f "$_dest"/$_soname
    done
}

bsdtar=$1
staging=$2
shift 2

# A trailing `--mode` selects where the closure libs are symlinked (see Usage).
# Strip it from the positional tar list before extraction; an env CLOSURE_MODE
# is the fallback default.
mode="${CLOSURE_MODE:-auto}"
tars=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode) mode="$2"; shift 2 ;;
    *) tars+=("$1"); shift ;;
  esac
done

extract_tars "$bsdtar" "$staging" "${tars[@]}"

multiarch=$(derive_multiarch "$staging") || exit 1

if [ "$mode" = auto ]; then
  # shellcheck disable=SC2310 # a test, not a step: its status is the answer
  if host_has_libc "$multiarch"; then
    mode=ldpath
  else
    mode=chroot
  fi
fi

case "$mode" in
  chroot) symlink_chroot_libs "$staging" "$multiarch" ;;
  ldpath) link_ldpath_libs "$staging" "$multiarch" "$staging/.ldpath" ;;
  run) : ;;
  *) echo "closure_setup: unknown --mode '$mode' (auto|chroot|ldpath|run)" >&2; exit 2 ;;
esac

printf '%s %s\n' "$multiarch" "$mode"
