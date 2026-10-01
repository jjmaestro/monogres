#!/bin/bash
# shellcheck disable=SC2154,SC2250,SC2292,SC2249,SC2312
# Hermetic pg_regress / pg_isolation_regress harness.
#
# Runs an upstream PostgreSQL regression suite against an INSTALLED artifact tree
# (relocated into the sandbox, private datadir, ZERO build tree, no host PG, no
# network), with the runtime library closure sourced from the sysroots, the
# test-execution analog of the hermetic build's sysroot_setup.sh. Each suite is
# one `bazel test` target; pg_regress runs its own throwaway `--temp-instance`.
#
# This is the shared harness the test-target codegen drives; the generator emits
# only the IDENTITY + SHAPE of a suite and the runfiles, and this script
# reconstructs the real invocation from the installed tree. Contract:
#
#   $1  closure_setup.sh        (the runtime-closure populator)
#   $2  sysroot_lib.sh          (shared extract/multiarch/symlink helpers, passed
#                                through to closure_setup)
#   $3  bsdtar                  (static; runs before any libc is present)
#   $4  runtime sysroot tar     (@pg//<v>/deps/runtime:sysroot_tar; carries glibc)
#   then a free mix, any order, of:
#     - $(rlocationpath ...) tree files: the install tree
#       (@pg//<v>/<opt>:tar.test) and the source tree (@pg//<v>/src:dir).
#       Classified by content:
#       `bin/initdb` => install-tree root (PGROOT); a dir containing
#       `src/test/regress/parallel_schedule` => source-tree root.
#     - --flag value selectors:
#         --kind regress|isolation|tap|setup|smoke|integration  (default: regress)
#         --suite <name>                        (outputdir subdir + log banner)
#         --schedule <basename>                 (schedule file under the srcdir)
#         --tests <name>                        (inline test list, repeatable; alt
#                                                to schedule)
#         --dlpath-from <rloc>                  (rloc of a regress.so dir => --dlpath)
#         --max-conc <N>                        (--max-concurrent-tests)
#         --version|--flavor|--option-set <v>   (informational)
#       external-extension lane (overlay a separately-built extension artifact
#       tar onto a writable copy of PGROOT, then test it):
#         --overlay-tar <rloc>                  (extension artifact tar; repeatable)
#         --ext-srcdir <rloc> / --ext-inputdir  (the extension's own source root +
#                                                its REGRESS --inputdir subdir)
#         --ext-runtime-from <rloc>             (the extension's runtime-deps tar,
#                                                layered onto the closure; repeatable)
#         --ext-name <name>                     (smoke: CREATE EXTENSION; repeatable)
#         --preload <lib> / --cascade           (smoke: shared_preload_libraries +
#                                                CREATE EXTENSION ... CASCADE)
#         --assertion-script <rloc>             (integration: script handed the
#                                                booted clusters; its rc is the verdict)
#         --num-clusters <N>                    (integration: clusters to boot on
#                                                127.0.0.1, ports PGPORT_0..N-1)
#
# Env: REGRESS_INITDB_TEMPLATE (1 when the install ships an initdb template,
#      PG17+) is informational: nothing reads it. TEST_UNDECLARED_OUTPUTS_DIR
#      (Bazel) collects regression.diffs + logs.
set -euo pipefail

# --- begin runfiles.bash initialization v3 ---
set +e
f=bazel_tools/tools/bash/runfiles/runfiles.bash
# shellcheck disable=SC1090
source "${RUNFILES_DIR:-/dev/null}/$f" 2>/dev/null ||
  source "$(grep -sm1 "^$f " "${RUNFILES_MANIFEST_FILE:-/dev/null}" | cut -f2- -d' ')" 2>/dev/null ||
  source "$0.runfiles/$f" 2>/dev/null ||
  source "$(grep -sm1 "^$f " "$0.runfiles_manifest" | cut -f2- -d' ')" 2>/dev/null ||
  source "$0.exe.runfiles/$f" 2>/dev/null ||
  { echo >&2 "ERROR: cannot find $f"; exit 1; }
set -e
# --- end runfiles.bash initialization v3 ---

[ "$#" -ge 4 ] || { echo "ERROR: usage: $0 <closure_setup> <sysroot_lib> <bsdtar> <runtime_tar> <trees...> [flags]" >&2; exit 2; }
closure_setup="$(rlocation "$1")"
sysroot_lib="$(rlocation "$2")"
bsdtar="$(rlocation "$3")"
runtime_tar="$(rlocation "$4")"
shift 4

kind="regress"
suite=""
schedule=""
tests=""
dlpath=""
max_conc=""
dbname=""
test_tar=""
tap_env_args=""
tap_locale=""
srcdir_subtree=""
tap_file=""
skip_reason=""
temp_config=""
temp_config_srcrel=""
regress_opts=""
version=""
flavor=""
optset=""
initdb=""
srcroot=""
run_cwd=""
exclude_tests=""
golden_cosmetic=""
initdb_mode=""
initdb_compat=""
inputdir_rel=""
mode="regress"
overlay_tars=""
ext_srcdir=""
ext_inputdir=""
ext_temp_config=""
ext_expecteddir=""
ext_temp_instance=""
ext_names=""
preload_libs=""
cascade=""
ext_runtime_tars=""
assertion_script=""
num_clusters=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --kind) kind="$2"; shift 2 ;;
    --suite) suite="$2"; shift 2 ;;
    --schedule) schedule="$2"; shift 2 ;;
    # One test name per flag, accumulated in the order given (pg_regress runs a
    # `--tests` list in order, and a suite's first test is often its setup).
    # Repeatable rather than one space-joined value because a rule's `args` are
    # Bourne-tokenized before they reach here: a single "a b c" arrives as three
    # argv entries, so the flag would take `a` and the rest would fall through
    # the loop and be dropped.
    --tests) tests="$tests $2"; shift 2 ;;
    # A test name to DROP from a --schedule-driven suite (the codegen cannot drop
    # a single test from a schedule, so the harness filters the schedule at run
    # time). For a known fork-divergent spec in an otherwise green schedule, e.g.
    # openHalo isolation `timeouts`. Repeatable, for the same reason as --tests.
    --exclude-tests) exclude_tests="$exclude_tests $2"; shift 2 ;;
    # accept a pg_regress failure whose diff is PURELY cosmetic psql table
    # rendering (trailing whitespace + separator dash/plus width, no data rows),
    # for a known fork golden diff, e.g. openHalo postgres_fdw EXPLAIN width.
    --golden-cosmetic) golden_cosmetic="$2"; shift 2 ;;
    --max-conc) max_conc="$2"; shift 2 ;;
    # the suite's exact pg_regress database (overrides the per-kind default
    # below). Every meson regress/isolation cmd names one; make/oracle fall back.
    --dbname) dbname="$2"; shift 2 ;;
    --temp-config-from)
      tc="$(rlocation "$2" 2>/dev/null || true)"
      if [ -n "$tc" ]; then temp_config="$tc"; fi
      shift 2 ;;
    # repo-root-relative path of an upstream --temp-config .conf that rides the
    # PG :src tree (modules test_slru / snapshot_too_old / worker_spi); resolved
    # to an absolute path below, once the source root is known. A checked-in
    # --temp-config-from (above) wins.
    --temp-config-srcrel) temp_config_srcrel="$2"; shift 2 ;;
    # verbatim pass-through to pg_regress (repeatable), e.g. --load-extension=<ext>.
    --regress-opt) regress_opts="$regress_opts $2"; shift 2 ;;
    --version) version="$2"; shift 2 ;;
    --flavor) flavor="$2"; shift 2 ;;
    --option-set) optset="$2"; shift 2 ;;
    --dlpath-from)
      d="$(rlocation "$2" 2>/dev/null || true)"
      [ -n "$d" ] && dlpath="$(dirname "$d")"
      shift 2 ;;
    # rloc of the `test` deps sysroot tar (@pg//<v>/deps/test:sysroot_tar),
    # layered onto the runtime closure for the TAP lane: supplies IPC::Run, the
    # PostgreSQL::Test driver dep deliberately kept out of the production runtime.
    --test-sysroot-from)
      t="$(rlocation "$2" 2>/dev/null || true)"
      [ -n "$t" ] && test_tar="$t"
      shift 2 ;;
    # K=V build-config env gate for the TAP lane (with_ldap, enable_injection_points,
    # ...), mirrored from the introspect TAP entry env; applied in the TAP branch.
    --tap-env) tap_env_args="$tap_env_args $2"; shift 2 ;;
    # The suite's source subtree (src/test/recovery, src/bin/pg_dump, ...) from
    # the introspect; the harness resolves srcdir against it directly.
    --srcdir-subtree) srcdir_subtree="$2"; shift 2 ;;
    # A single TAP .pl basename to run (per-.pl target, e.g. 001_stream_rep);
    # empty runs every t/*.pl in the suite.
    --tap-file) tap_file="$2"; shift 2 ;;
    # An external TAP suite's node locale (e.g. C.UTF-8); exported before the .pl
    # so PostgreSQL::Test's initdb picks that encoding (default C / SQL_ASCII).
    --tap-locale) tap_locale="$2"; shift 2 ;;
    # host-capability TAP test (e.g. a controlling-terminal pty); the harness
    # TAP-skips it (see below) so the hermetic suite stays green.
    --skip-reason) skip_reason="$2"; shift 2 ;;
    # IvorySQL oracle-mode template: see the oracle template block below.
    --initdb-mode) initdb_mode="$2"; shift 2 ;;
    --initdb-compat) initdb_compat="$2"; shift 2 ;;
    # explicit <inputdir> relative to the source root (main oracle suite).
    --inputdir-rel) inputdir_rel="$2"; shift 2 ;;
    # interactive psql dev mode (bazel run, un-sandboxed).
    --mode) mode="$2"; shift 2 ;;
    # rloc of ONE extension artifact tar (repeatable), overlaid onto a writable
    # copy of PGROOT so a separately-built extension's .so/.control/.sql
    # land where PG (pre-PG18) resolves them. External lane only.
    --overlay-tar)
      t="$(rlocation "$2" 2>/dev/null || true)"
      if [ -n "$t" ]; then overlay_tars="$overlay_tars $t"; fi
      shift 2 ;;
    # rloc of the external extension's source-tree root (its sql/+expected/),
    # joined with --ext-inputdir. External source has no
    # src/test/regress/parallel_schedule for the default classifier.
    --ext-srcdir)
      d="$(rlocation "$2" 2>/dev/null || true)"
      [ -n "$d" ] && ext_srcdir="$d"
      shift 2 ;;
    --ext-inputdir) ext_inputdir="$2"; shift 2 ;;
    # External regress: a --temp-config .conf inside the extension's OWN source
    # tree (relative to --ext-srcdir, e.g. pgaudit.conf), and an --expecteddir
    # override (relative to --ext-srcdir) for a suite that keeps expected/ outside
    # its --inputdir (pg_qualstats: sql under test/, expected/ at the source root).
    --ext-temp-config) ext_temp_config="$2"; shift 2 ;;
    --ext-expecteddir) ext_expecteddir="$2"; shift 2 ;;
    # External regress: the suite's own --temp-instance, relative to --ext-srcdir
    # (age's `regress/instance`), for a test that names the resulting datadir by
    # that relative path.
    --ext-temp-instance) ext_temp_instance="$2"; shift 2 ;;
    # External smoke lane: the extension name(s) to CREATE EXTENSION (repeatable;
    # the catalog dir is not always the extension name, e.g. pgvector -> vector),
    # the libraries to put in shared_preload_libraries before boot (repeatable,
    # e.g. citus), CASCADE on the CREATE EXTENSION, and the rloc of the
    # extension's own runtime-deps sysroot tar (repeatable) layered onto the
    # closure so its .so resolves its NEEDED third-party libs (citus: libcurl,
    # liblz4, libssl, libzstd). --ext-runtime-from also rides the regress lane.
    --ext-name) ext_names="$ext_names $2"; shift 2 ;;
    --preload) preload_libs="$preload_libs $2"; shift 2 ;;
    --cascade) cascade="1"; shift ;;
    --ext-runtime-from)
      t="$(rlocation "$2" 2>/dev/null || true)"
      if [ -n "$t" ]; then ext_runtime_tars="$ext_runtime_tars $t"; fi
      shift 2 ;;
    # integration lane: the assertion script (rloc) handed the booted clusters,
    # and how many clusters to boot.
    --assertion-script)
      a="$(rlocation "$2" 2>/dev/null || true)"
      if [ -n "$a" ]; then assertion_script="$a"; fi
      shift 2 ;;
    --num-clusters) num_clusters="$2"; shift 2 ;;
    --*) echo "WARN: ignoring unknown flag $1" >&2; shift 2 ;;
    *)
      r="$(rlocation "$1" 2>/dev/null || true)"
      if [ -n "$r" ]; then
        # initdb marks the install-tree root, reached via two runfiles shapes:
        # meson stages the tree as individual files (a positional IS the
        # `.../bin/initdb` leaf), while make stages it as one tree artifact (a
        # positional is the tree-ROOT dir that CONTAINS `bin/initdb`).
        case "$r" in
          */bin/initdb) initdb="$r" ;;
          *) [ -z "$initdb" ] && [ -f "$r/bin/initdb" ] && initdb="$r/bin/initdb" ;;
        esac
        if [ -z "$srcroot" ] && [ -f "$r/src/test/regress/parallel_schedule" ]; then
          srcroot="$r"
        fi
      fi
      shift ;;
  esac
done

# meson's `postgresql:setup` (exitcode) targets are build-tree setup steps with
# no meaning against an installed tree; exit 0 with a SKIP banner so the suite
# still enumerates. (TAP runs for real, below, after the closure is assembled.)
case "$kind" in
  setup)
    echo "SKIP: kind=$kind (suite=$suite) not run in the hermetic lane" >&2
    exit 0 ;;
esac

# A host-capability TAP test the codegen marks with --skip-reason: the hermetic
# sandbox cannot provide the capability (e.g. a controlling-terminal pty) and the
# suite cannot skip on its own (IO::Pty rides the closure via libipc-run-perl),
# so emit a TAP skip-all and exit 0, the hermetic analog of the suite's own
# `skip_all`. It still runs for real on a host with the capability (drop the arg).
if [ -n "$skip_reason" ]; then
  echo "1..0 # SKIP $skip_reason" >&2
  exit 0
fi

# -running suites expect a pre-existing server (--use-existing). Every suite
# here runs its own --temp-instance, so skip them.
case "$suite" in
  *-running)
    echo "SKIP: suite=$suite (use-existing-server) not run in the --temp-instance lane" >&2
    exit 0 ;;
esac

[ -n "$initdb" ] || { echo "ERROR: bin/initdb not found among install-tree runfiles" >&2; exit 1; }
# The external regress lane reads its source from --ext-srcdir, and the smoke /
# integration lanes read no PG source at all, so require a PG srcroot only for
# the core/contrib lane (no --ext-srcdir and not an external boot kind).
case "$kind" in
  smoke | integration) ;;
  *)
    if [ -z "$ext_srcdir" ]; then
      [ -n "$srcroot" ] || { echo "ERROR: source tree (src/test/regress/parallel_schedule) not found" >&2; exit 1; }
    fi
    ;;
esac

# An introspect-derived --temp-config names a .conf in the suite's OWN source
# subtree (it rides the PG :src tree); resolve it against the located source root
# now that srcroot is known, unless a checked-in --temp-config-from already set
# one. Modules like test_slru / snapshot_too_old depend on this overlay
# (shared_preload_libraries); without it CREATE EXTENSION errors "must be loaded
# with shared_preload_libraries".
if [ -z "$temp_config" ] && [ -n "$temp_config_srcrel" ] && [ -n "$srcroot" ]; then
  temp_config="$srcroot/$temp_config_srcrel"
  [ -f "$temp_config" ] || { echo "ERROR: --temp-config-srcrel '$temp_config_srcrel' not found under source root" >&2; exit 1; }
fi

PGROOT="$(dirname "$(dirname "$initdb")")"

# ---- runtime closure: extract it and make its libraries loadable ----
# setup_closure <tar>...: closure_setup.sh extracts the tars into $CLOSURE and
# picks how its libraries are found; sets `multiarch` and `lib_mode`.
#   chroot: the empty hermetic sandbox, where ld.so finds the closure through
#           the chroot's standard lib paths, and each lane bridges PGROOT/lib
#           there too (PG is built rpath=false).
#   ldpath: any root with its own loader and glibc, which the action cannot
#           write (a remote worker, an un-sandboxed run): through
#           LD_LIBRARY_PATH, PGROOT/lib first so PG's own client libs win over
#           a same-named closure lib (see the smoke lane), then the closure
#           without glibc's own libs, which stay the root's.
# Call it after PGROOT is final (the extension overlay replaces it).
setup_closure() {
  local out
  out="$(bash "$closure_setup" "$sysroot_lib" "$bsdtar" "$CLOSURE" "$@")" || exit 1
  multiarch="${out%% *}"
  lib_mode="${out##* }"
  if [ "$lib_mode" = ldpath ]; then
    export LD_LIBRARY_PATH="$PGROOT/lib:$CLOSURE/.ldpath${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  fi
  echo "   runtime closure: $multiarch, libraries by $lib_mode" >&2
}

# --- interactive psql dev mode (bazel run, un-sandboxed, inside the container) ---
# Spins the temp instance the test lane would, then drops into psql instead of
# pg_regress. The container has the ELF loader + glibc, so the runtime closure
# is reached via LD_LIBRARY_PATH (no chroot /lib symlink; this is not sandboxed).
if [ "$mode" = "psql" ]; then
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/pgpsql.XXXXXX")"
  # Stop the server cleanly (-w waits for the postmaster to exit) BEFORE removing
  # the datadir; an unwaited `-m immediate` lets the WAL writer outlive pg_ctl and
  # PANIC on the vanishing `pg_wal/` as `rm -rf` races it. Full bin path: psql mode
  # does not put `bin/` on PATH.
  trap '"$PGROOT/bin/pg_ctl" -D "$WORK/data" -m fast -w stop >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT INT TERM
  CLOSURE="$WORK/closure"
  multiarch="$(bash "$closure_setup" "$sysroot_lib" "$bsdtar" "$CLOSURE" "$runtime_tar" --mode run)"
  multiarch="${multiarch%% *}"
  export LD_LIBRARY_PATH="$CLOSURE/lib/$multiarch:$CLOSURE/usr/lib/$multiarch:$PGROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  # perl/python stdlib dirs are release-versioned; resolve the versioned dir
  # names from the closure (bookworm 5.36/3.11, trixie 5.40/3.13) instead of
  # hardcoding one release. Debian keeps core perl modules under the
  # two-component dir (perl/5.40, not 5.40.1), so pick that. Tcl is 8.6 across
  # releases (deps-pinned).
  perl_ver=""
  for d in "$CLOSURE/usr/share/perl"/[0-9]*; do
    case "${d##*/}" in
      *.*.*) : ;;
      *.*) [ -d "$d" ] && perl_ver="${d##*/}" ;;
    esac
  done
  py_dir=""
  for d in "$CLOSURE/usr/lib"/python3.*; do [ -d "$d" ] && py_dir="${d##*/}"; done
  export PYTHONHOME="$CLOSURE/usr"
  export PYTHONPATH="$CLOSURE/usr/lib/$py_dir:$CLOSURE/usr/lib/$py_dir/lib-dynload"
  export PYTHONNOUSERSITE=1
  export PERL5LIB="$CLOSURE/usr/lib/$multiarch/perl-base:$CLOSURE/usr/lib/$multiarch/perl/$perl_ver:$CLOSURE/usr/share/perl/$perl_ver:$CLOSURE/usr/share/perl5"
  export TCL_LIBRARY="$CLOSURE/usr/share/tcltk/tcl8.6"
  export TCL8_6_TM_PATH="$CLOSURE/usr/share/tcltk/tcl8.6/tcl8"
  export LC_ALL=C LANG=C
  SOCK="$(mktemp -d /tmp/pgr.XXXXXX)"
  "$PGROOT/bin/initdb" -D "$WORK/data" --no-locale -U postgres >&2
  "$PGROOT/bin/pg_ctl" -D "$WORK/data" -o "-k '$SOCK' -p 5432 -c listen_addresses=''" -w start >&2
  echo "== psql dev instance: v=${version:-?}/${flavor:-?}/${optset:-?} datadir=$WORK/data ==" >&2
  PGHOST="$SOCK" PGPORT=5432 "$PGROOT/bin/psql" -U postgres -d postgres "$@"
  exit $?
fi

# Extension-test lane: overlay separately-built extension artifact tars
# onto a WRITABLE copy of the PG install tree, then run against the merge. The
# runfiles PGROOT is read-only and PG (pre-PG18) only searches pkglibdir +
# SHAREDIR/extension under its own install root. The shared build engine
# (`ext_build`) tars its install dir as `.`, so each tar roots at
# `./<flavor>/<base_v>/...` (the relocation prefix); strip those three leading
# components so `lib/` + `share/extension/` land at the PGROOT root. cp -al
# hardlinks the (large) PG tree near-free.
if [ -n "$overlay_tars" ]; then
  MERGED="$TEST_TMPDIR/pgroot-${suite:-$kind}"
  rm -rf "$MERGED" 2>/dev/null || true
  mkdir -p "$MERGED"
  cp -al "$PGROOT/." "$MERGED/" 2>/dev/null || cp -a "$PGROOT/." "$MERGED/"
  chmod -R u+w "$MERGED" 2>/dev/null || true
  # shellcheck disable=SC2086  # intentional word-split: space-separated rlocs
  for t in $overlay_tars; do
    "$bsdtar" -xf "$t" -C "$MERGED" --strip-components=3 2>/dev/null || {
      echo "ERROR: failed to overlay extension tar: $t" >&2; exit 1; }
  done
  echo "   overlaid $(printf '%s' "$overlay_tars" | wc -w) extension tar(s) onto a writable PGROOT" >&2
  PGROOT="$MERGED"
fi

# ---- smoke kind: golden-free CREATE EXTENSION exit-check (external lane) ----
# The always-on floor for every external extension: boot a throwaway temp
# instance off the (overlaid) install tree and run CREATE EXTENSION for each
# --ext-name under ON_ERROR_STOP, so a broken build/install/load (a missing .so,
# an unsatisfied dlopen, a bad .control/.sql) surfaces as a non-zero exit. No
# expected output, one cluster, no pg_regress. Self-contained like the psql dev
# mode above, but sandboxed: the runtime closure is reached as `setup_closure`
# picks, with the extension's OWN runtime deps (--ext-runtime-from) layered on
# so its .so resolves its NEEDED third-party libraries.
if [ "$kind" = "smoke" ]; then
  [ -n "$ext_names" ] || { echo "ERROR: smoke kind needs at least one --ext-name" >&2; exit 1; }
  export LC_ALL=C LANG=C
  CLOSURE="${TEST_TMPDIR:?TEST_TMPDIR unset}/closure"
  # shellcheck disable=SC2086  # intentional word-split: space-separated ext runtime rlocs
  setup_closure "$runtime_tar" $ext_runtime_tars

  # locale data: initdb runs glibc `locale -a` against the compiled-in absolute
  # /usr/lib/locale to seed pg_collation, so bridge the closure's locale dir
  # there (the regress lane runs the identical bridge below).
  if [ -d "$CLOSURE/usr/lib/locale" ] && [ ! -e /usr/lib/locale ]; then
    mkdir -p /usr/lib 2>/dev/null || true
    ln -s "$CLOSURE/usr/lib/locale" /usr/lib/locale 2>/dev/null || true
  fi

  # PG was built rpath=false: bridge its own client libs (libpq.so.5, ...) from
  # PGROOT/lib into the chroot's multiarch path so a dlopen'd extension module
  # that links them (e.g. citus -> libpq) resolves. `-f` so PG's client libs WIN
  # over a same-named lib the runtime closure may carry: a Debian client lib
  # (e.g. libpq5) can be older than PG's own, and a PG binary would otherwise
  # load it and die on a missing newer symbol. PG's client libs are
  # version-locked to its own binaries, so they are authoritative.
  if [ "$lib_mode" = chroot ]; then
    pg_libdst="/usr/lib/$multiarch"
    mkdir -p "$pg_libdst" 2>/dev/null || true
    for src in "$PGROOT"/lib/*.so*; do
      [ -e "$src" ] || continue
      dst="$pg_libdst/$(basename "$src")"
      ln -sf "$src" "$dst" 2>/dev/null || true
    done
  fi

  SMOKE_DATA="$TEST_TMPDIR/smoke-data"
  # Short socket dir: the runfiles/TEST_TMPDIR paths exceed sun_path (107).
  SOCK="$(mktemp -d /tmp/pgr.XXXXXX 2>/dev/null || mktemp -d)"
  # Stop the postmaster cleanly before the sandbox tears down the datadir (an
  # unwaited stop lets the WAL writer PANIC on the vanishing pg_wal).
  trap '"$PGROOT/bin/pg_ctl" -D "$SMOKE_DATA" -m fast -w stop >/dev/null 2>&1 || true' EXIT INT TERM
  "$PGROOT/bin/initdb" -D "$SMOKE_DATA" --no-locale -U postgres >&2
  pg_opts="-k '$SOCK' -p 5432 -c listen_addresses=''"
  if [ -n "$preload_libs" ]; then
    # space-separated lib names -> a single shared_preload_libraries CSV.
    csv="$(printf '%s' "$preload_libs" | tr -s ' ' ',' | sed 's/^,//; s/,$//')"
    pg_opts="$pg_opts -c shared_preload_libraries='$csv'"
  fi
  "$PGROOT/bin/pg_ctl" -D "$SMOKE_DATA" -o "$pg_opts" -w start >&2
  echo "== smoke v=${version:-?}/${flavor:-?}/${optset:-?} exts=$ext_names cascade=${cascade:-0} ==" >&2
  casc=""
  [ -n "$cascade" ] && casc=" CASCADE"
  rc=0
  # shellcheck disable=SC2086  # intentional word-split: space-separated ext names
  for e in $ext_names; do
    echo "== smoke: CREATE EXTENSION $e$casc ==" >&2
    if ! PGHOST="$SOCK" PGPORT=5432 "$PGROOT/bin/psql" -U postgres -d postgres \
        -v ON_ERROR_STOP=1 -c "CREATE EXTENSION \"$e\"$casc;"; then
      echo "ERROR: CREATE EXTENSION $e failed" >&2
      rc=1
      break
    fi
  done
  [ "$rc" = 0 ] && echo "OK: smoke ${ext_names} passed" >&2
  exit "$rc"
fi

# ---- integration kind: multi-cluster assertion (external lane) ----
# Boot N independent clusters off the (overlaid) install tree, each on its own
# 127.0.0.1 TCP port, then hand them to an assertion script (the extension's own
# cross-cluster test, e.g. citus distributing a table across workers). Golden-
# free: the assertion script runs under ON_ERROR_STOP and its exit code is the
# verdict. Self-contained and sandboxed like the smoke lane; the private netns
# gives each test action its own loopback, so a deterministic port offset needs
# no bind probe.
if [ "$kind" = "integration" ]; then
  [ -n "$assertion_script" ] || { echo "ERROR: integration kind needs --assertion-script" >&2; exit 1; }
  n="${num_clusters:-1}"
  export LC_ALL=C LANG=C
  CLOSURE="${TEST_TMPDIR:?TEST_TMPDIR unset}/closure"
  # shellcheck disable=SC2086  # intentional word-split: space-separated ext runtime rlocs
  setup_closure "$runtime_tar" $ext_runtime_tars

  # locale + PG client-lib bridges (see the regress lane for the rationale).
  if [ -d "$CLOSURE/usr/lib/locale" ] && [ ! -e /usr/lib/locale ]; then
    mkdir -p /usr/lib 2>/dev/null || true
    ln -s "$CLOSURE/usr/lib/locale" /usr/lib/locale 2>/dev/null || true
  fi
  if [ "$lib_mode" = chroot ]; then
    pg_libdst="/usr/lib/$multiarch"
    mkdir -p "$pg_libdst" 2>/dev/null || true
    for src in "$PGROOT"/lib/*.so*; do
      [ -e "$src" ] || continue
      dst="$pg_libdst/$(basename "$src")"
      [ -e "$dst" ] && continue
      ln -s "$src" "$dst" 2>/dev/null || true
    done
  fi
  # Cross-cluster connections go by host (citus_add_node host=127.0.0.1), so
  # pin localhost and give 127.0.0.1 a files-only resolution.
  [ -e /etc/hosts ] || printf '127.0.0.1 localhost\n' > /etc/hosts 2>/dev/null || true
  [ -e /etc/nsswitch.conf ] || printf 'hosts: files\n' > /etc/nsswitch.conf 2>/dev/null || true

  preload_csv=""
  if [ -n "$preload_libs" ]; then
    preload_csv="$(printf '%s' "$preload_libs" | tr -s ' ' ',' | sed 's/^,//; s/,$//')"
  fi

  # Deterministic free-port base: a private netns per action means no collision,
  # so derive a stable offset from BASHPID rather than probing for a free port.
  port_base=$((20000 + (BASHPID % 20000)))
  datadirs=()
  ports=()
  # Stop every started cluster cleanly before the sandbox tears down the
  # datadirs (an unwaited stop lets a WAL writer PANIC on the vanishing pg_wal).
  # shellcheck disable=SC2329  # invoked via the trap below, not directly
  _stop_all() {
    [ "${#datadirs[@]}" -gt 0 ] || return 0
    local d
    for d in "${datadirs[@]}"; do
      "$PGROOT/bin/pg_ctl" -D "$d" -m fast -w stop >/dev/null 2>&1 || true
    done
  }
  trap _stop_all EXIT INT TERM

  for ((i = 0; i < n; i++)); do
    d="$TEST_TMPDIR/cluster-$i"
    p=$((port_base + i))
    sock="$(mktemp -d /tmp/pgr.XXXXXX 2>/dev/null || mktemp -d)"
    "$PGROOT/bin/initdb" -D "$d" --no-locale -U postgres >&2
    datadirs+=("$d")
    ports+=("$p")
    pg_opts="-k '$sock' -p $p -c listen_addresses='127.0.0.1'"
    [ -n "$preload_csv" ] && pg_opts="$pg_opts -c shared_preload_libraries='$preload_csv'"
    "$PGROOT/bin/pg_ctl" -D "$d" -o "$pg_opts" -w start >&2
  done

  # The assertion script reaches the clusters over TCP via these: PGHOST +
  # PGPORT_0..N-1 (PGPORT_0 is the conventional coordinator), PGPORTS (the
  # space-separated list), NUM_CLUSTERS, and bin/ on PATH.
  export PGROOT
  export PATH="$PGROOT/bin:$PATH"
  export NUM_CLUSTERS="$n"
  export PGHOST="127.0.0.1"
  export PGPORTS="${ports[*]}"
  for i in "${!ports[@]}"; do
    export "PGPORT_$i=${ports[$i]}"
  done
  echo "== integration suite=${suite:-?} clusters=$n ports=${ports[*]} v=${version:-?}/${flavor:-?} ==" >&2
  bash "$assertion_script"
  exit $?
fi

# Runner by kind. The pgxs test infra installs under pkglibdir: `lib/pgxs` for
# every in-tree flavor, while a base built elsewhere may nest it under
# `lib/postgresql/pgxs`. So locate the runner by name under PGROOT/lib rather
# than hardcoding the pgxs subpath.
case "$kind" in
  isolation)
    runner="$(find "$PGROOT/lib" -type f -name pg_isolation_regress 2>/dev/null | head -1)"
    dbname="${dbname:-isolation_regression}"
    ;;
  *)
    runner="$(find "$PGROOT/lib" -type f -name pg_regress 2>/dev/null | head -1)"
    dbname="${dbname:-regression}"
    ;;
esac
if [ ! -x "$runner" ]; then
  echo "ERROR: runner not executable: $runner" >&2
  exit 1
fi

# Input/source dir by suite. Core suites (regress / isolation) live under
# src/test/<kind>; contrib + test-module suites bring their own sql|specs +
# expected and run with CWD there (their `\copy`/spec paths are relative). This
# holds for BOTH kinds: a contrib suite classified isolation (e.g. it ships a
# .spec) still lives at contrib/<suite>, not the core src/test/isolation.
if [ -z "$suite" ] || [ "$suite" = "regress" ] || [ "$suite" = "isolation" ]; then
  if [ "$kind" = "isolation" ]; then
    srcdir="$srcroot/src/test/isolation"
  else
    srcdir="$srcroot/src/test/regress"
  fi
elif [ -z "$ext_srcdir" ]; then
  # An external extension supplies its own source via --ext-srcdir (resolved
  # below), so it does not use this PG-tree name-based srcdir guess.
  #
  # contrib, test-module, PL-language, and the per-component TAP suites
  # (src/bin/<tool>, src/test/recovery, ...) bring their own sql|specs|t +
  # expected and run with CWD there. pg_regress reads its inputs from
  # <inputdir>/sql (regress) or <inputdir>/specs (isolation); TAP reads t/*.pl.
  need="sql"
  [ "$kind" = "isolation" ] && need="specs"
  [ "$kind" = "tap" ] && need="t"
  if [ -n "$srcdir_subtree" ]; then
    # The introspect names the exact source subtree (src/test/modules/brin,
    # src/test/recovery, src/bin/pg_dump, contrib/amcheck, ...), so resolve the
    # srcdir directly instead of guessing from the slug.
    srcdir="$srcroot/$srcdir_subtree"
    [ -d "$srcdir/$need" ] || {
      echo "ERROR: no '$need' dir at subtree '$srcdir_subtree' (suite '$suite')" >&2
      exit 1
    }
  else
    # A subtree-less suite: guess the source dir from the slug. PL languages
    # live under src/pl/ with a couple non-uniform dirs (pltcl -> src/pl/tcl,
    # plpgsql -> src/pl/plpgsql/src); pick the first candidate that actually
    # holds the inputs, not merely an existing directory.
    cands="contrib/$suite src/test/modules/$suite src/pl/$suite"
    case "$suite" in
      pltcl) cands="$cands src/pl/tcl" ;;
      plpgsql) cands="$cands src/pl/plpgsql/src" ;;
    esac
    srcdir=""
    for cand in $cands; do
      if [ -d "$srcroot/$cand/$need" ]; then
        srcdir="$srcroot/$cand"
        break
      fi
    done
    [ -n "$srcdir" ] || {
      echo "ERROR: no '$need' dir for suite '$suite' (tried: $cands)" >&2
      exit 1
    }
  fi
  run_cwd="$srcdir"
fi

# Explicit-inputdir overrides (take precedence over the name-derived srcdir,
# so the core path stays byte-identical when neither is set):
#  - --inputdir-rel: a suite whose tree the name-resolver does not know (the
#    main oracle suite at src/oracle_test/regress).
#  - --ext-srcdir: an external extension's OWN source (its REGRESS_OPTS
#    --inputdir), joined with --ext-inputdir (e.g. pgvector's `test`).
if [ -n "$inputdir_rel" ]; then
  srcdir="$srcroot/$inputdir_rel"
  [ -d "$srcdir" ] || { echo "ERROR: --inputdir-rel '$inputdir_rel' not found under source root" >&2; exit 1; }
  [ "$kind" = "isolation" ] && run_cwd="$srcdir"
elif [ -n "$ext_srcdir" ]; then
  srcdir="$ext_srcdir${ext_inputdir:+/$ext_inputdir}"
  run_cwd="$srcdir"
fi

# External extension --temp-config: a .conf in the extension's own source tree
# (its REGRESS_OPTS --temp-config, e.g. pgaudit.conf or regress/age_regression.conf),
# named relative to --ext-srcdir and resolved to an absolute path so it holds
# regardless of the run CWD.
if [ -n "$ext_temp_config" ] && [ -n "$ext_srcdir" ]; then
  temp_config="$ext_srcdir/$ext_temp_config"
  [ -f "$temp_config" ] || { echo "ERROR: --ext-temp-config '$ext_temp_config' not found under ext source root" >&2; exit 1; }
fi

# External regress shared_preload_libraries: a suite that needs a preload but
# ships no --temp-config .conf (pg_qualstats / pg_stat_kcache need
# pg_stat_statements + themselves). Synthesize a minimal overlay; when the suite
# ALSO named a --temp-config, prepend it so both apply.
if [ -n "$preload_libs" ] && [ "$kind" = "regress" ]; then
  gen_tc="${TEST_TMPDIR:?}/ext-preload.conf"
  : > "$gen_tc"
  [ -n "$temp_config" ] && cat "$temp_config" >> "$gen_tc"
  csv="$(echo "$preload_libs" | sed 's/^ *//; s/  */, /g')"
  printf "shared_preload_libraries = '%s'\n" "$csv" >> "$gen_tc"
  temp_config="$gen_tc"
fi

# regress.so is captured into the install tree's lib/postgresql/ by pg_build's
# postfix_script, so default --dlpath there for the regress kind (test_setup.sql
# does CREATE FUNCTION ... AS '@libdir@/regress.so'). An explicit --dlpath-from
# (a separate :test-libs label) overrides this. Contrib/isolation need no dlpath.
if [ "$kind" = "regress" ] && [ -z "$dlpath" ] && [ -e "$PGROOT/lib/postgresql/regress.so" ]; then
  dlpath="$PGROOT/lib/postgresql"
fi

# ---- runtime closure (test-execution analog of sysroot_setup.sh) ----
export LC_ALL=C LANG=C
CLOSURE="${TEST_TMPDIR:?TEST_TMPDIR unset}/closure"
# The TAP lane passes a `test` deps sysroot tar (IPC::Run), and an external
# regress suite passes its extension's runtime-deps tar(s); closure_setup.sh is
# additive and multi-tar, so layer either onto the runtime closure when present.
# shellcheck disable=SC2086  # intentional: ${test_tar:+...} 0/1 arg + ext runtime word-split
setup_closure "$runtime_tar" ${test_tar:+"$test_tar"} $ext_runtime_tars

# tzdata: PG is built --with-system-tzdata=/usr/share/zoneinfo, so pg_regress
# reads whatever timezone database lives there at run time. The runtime closure
# carries the pinned apt-snapshot tzdata, which drifts ahead of each PG minor's
# frozen expected-output as IANA refines historical zones (e.g. Asia/Manila's
# pre-1900 LMT), shifting the timestamptz/horology goldens. Compile THIS
# version's OWN bundled tzdata -- the release its goldens were generated against
# -- with the closure's zic, exactly as PG's `make install` does
# (zic -d <dir> tzdata.zi, no extra options), into a private zoneinfo so the
# tz-sensitive suites match their goldens regardless of the snapshot. Fall back
# to the snapshot tzdata when the bundled source or zic is absent.
zoneinfo="$CLOSURE/usr/share/zoneinfo"
if [ -f "$srcroot/src/timezone/data/tzdata.zi" ] && [ -x "$CLOSURE/usr/sbin/zic" ]; then
  if "$CLOSURE/usr/sbin/zic" -d "$CLOSURE/usr/share/zoneinfo.pg" \
      "$srcroot/src/timezone/data/tzdata.zi" 2>/dev/null; then
    zoneinfo="$CLOSURE/usr/share/zoneinfo.pg"
  fi
fi
# Bridge the configured absolute system_tzdata path to the chosen zoneinfo, and
# satisfy Debian tzdata's relative zoneinfo/localtime -> ../../../etc/localtime
# (resolves to $CLOSURE/etc/localtime through the bridged dir) so
# pg_timezone_names() works.
if [ -d "$zoneinfo" ] && [ ! -e /usr/share/zoneinfo ]; then
  mkdir -p /usr/share 2>/dev/null || true
  ln -s "$zoneinfo" /usr/share/zoneinfo 2>/dev/null || true
fi
mkdir -p "$CLOSURE/etc" 2>/dev/null || true
[ -e "$CLOSURE/etc/localtime" ] || ln -s "$zoneinfo/UTC" "$CLOSURE/etc/localtime" 2>/dev/null || true
if [ ! -e /etc/localtime ]; then
  mkdir -p /etc 2>/dev/null || true
  ln -s "$zoneinfo/UTC" /etc/localtime 2>/dev/null || true
fi

# locale data: glibc's `locale -a` (which initdb runs to seed pg_collation via
# pg_import_system_collations) scans the compiled-in absolute /usr/lib/locale,
# not $CLOSURE or LOCPATH. libc-bin ships C.utf8 there, so bridge the closure's
# locale dir to the absolute path; without it initdb sees only the built-in
# C/POSIX and warns "no usable system locales were found".
if [ -d "$CLOSURE/usr/lib/locale" ] && [ ! -e /usr/lib/locale ]; then
  mkdir -p /usr/lib 2>/dev/null || true
  ln -s "$CLOSURE/usr/lib/locale" /usr/lib/locale 2>/dev/null || true
fi

# ---- loopback name resolution (PG<=14 statistics collector self-test) ----
# PG<=14 (the openHalo base) runs its statistics collector over a UDP socket it
# self-tests against `localhost`. In the hermetic network namespace `localhost`
# resolves to `::1` first and the IPv6 loopback datagram path is non-functional,
# so the collector disables itself, forces `track_counts=off`, and the core
# `stats` regression test both stalls (its bounded poll loop never early-exits)
# and golden-diffs. Pin `localhost` to the IPv4 loopback (which is up) with a
# files-only resolution so the self-test succeeds. No-op for PG>=15 (shared-
# memory cumulative stats; no collector socket). The sandbox mounts only
# /etc/passwd, so /etc/hosts + /etc/nsswitch.conf are absent and writable here;
# nsswitch keeps passwd/group on `files` (the mounted /etc/passwd) so getpwuid
# still resolves.
if [ ! -e /etc/hosts ]; then
  printf '127.0.0.1 localhost\n' > /etc/hosts 2>/dev/null || true
fi
if [ ! -e /etc/nsswitch.conf ]; then
  printf 'passwd: files\ngroup: files\nshadow: files\nhosts: files\n' > /etc/nsswitch.conf 2>/dev/null || true
fi

# PG was built with rpath=false: bridge its own client libs (libpq.so.5, ...)
# from PGROOT/lib into the chroot's standard multiarch path, as the OCI runtime
# layer would (the ldpath lane has PGROOT/lib on LD_LIBRARY_PATH instead).
# Backend modules under PGROOT/lib/postgresql load via pkglibdir.
if [ "$lib_mode" = chroot ]; then
  pg_libdst="/usr/lib/$multiarch"
  mkdir -p "$pg_libdst" 2>/dev/null || true
  for src in "$PGROOT"/lib/*.so*; do
    [ -e "$src" ] || continue
    dst="$pg_libdst/$(basename "$src")"
    [ -e "$dst" ] && continue
    ln -s "$src" "$dst" 2>/dev/null || true
  done
fi

# ---- embedded-PL interpreter library roots (plpython3u / plperl / pltcl) ----
# The PL .so's embed an interpreter that resolves its stdlib from compiled-in
# absolute Debian paths (/usr/lib/python3.N, /usr/share/perl/5.NN,
# /usr/share/tcltk/tcl8.6); those trees live under $CLOSURE in the relocated
# closure (Python/Tcl stdlibs ride the runtime closure transitively; Perl needs
# the perl-base + perl-modules-<ver> runtime deps). Point each interpreter's
# search root there; inherited by the postmaster pg_regress starts, so a dlopen'd
# PL module finds its modules instead of crashing the backend.
#
# The perl and python stdlib dirs are release-versioned, and the exact versions
# ride the active Debian release's runtime closure (bookworm perl 5.36 / python
# 3.11, trixie perl 5.40 / python 3.13), so resolve the versioned dir names from
# the closure rather than baking one release's numbers in. Debian keeps its core
# perl modules under the two-component version dir (perl/5.40, beside the
# three-component 5.40.1 site dir), so select that one. Tcl is pinned to 8.6 by
# the deps across releases, so its paths stay literal.
perl_ver=""
for d in "$CLOSURE/usr/share/perl"/[0-9]*; do
  case "${d##*/}" in
    *.*.*) : ;;
    *.*) [ -d "$d" ] && perl_ver="${d##*/}" ;;
  esac
done
py_dir=""
for d in "$CLOSURE/usr/lib"/python3.*; do [ -d "$d" ] && py_dir="${d##*/}"; done
export PYTHONHOME="$CLOSURE/usr"
export PYTHONPATH="$CLOSURE/usr/lib/$py_dir:$CLOSURE/usr/lib/$py_dir/lib-dynload"
export PYTHONNOUSERSITE=1
export PERL5LIB="$CLOSURE/usr/lib/$multiarch/perl-base:$CLOSURE/usr/lib/$multiarch/perl/$perl_ver:$CLOSURE/usr/share/perl/$perl_ver:$CLOSURE/usr/share/perl5"
export TCL_LIBRARY="$CLOSURE/usr/share/tcltk/tcl8.6"
# pltcl's clock.tcl does `package require msgcat`, a Tcl `.tm` module under
# $TCL_LIBRARY/tcl8/ (Debian layout). Tcl seeds its module search path from
# compiled-in roots that point at absent host paths, so point the
# version-keyed TM-path env var at the closure's module dir; without it
# `package require msgcat 1.6` fails inside any clock/locale-using PL/Tcl proc.
export TCL8_6_TM_PATH="$CLOSURE/usr/share/tcltk/tcl8.6/tcl8"

# ---- TAP lane (perl PostgreSQL::Test), mirroring src/tools/testwrap ----
# meson drives every test through src/tools/testwrap (a thin python wrapper); we
# run the .pl directly, exactly as the regress lane bypasses testwrap to invoke
# pg_regress with the introspect args. We replicate ONLY testwrap's
# behaviour-affecting setup (chdir to srcdir, TESTDATADIR/TESTLOGDIR,
# PG_TEST_EXTRA). Its meson result-tracking (the testrun/ dir, the
# test.start/success/fail markers, the `# TODO` stdout munge for meson bug
# #13183, and the --skip short-circuit) is meson-only and intentionally dropped;
# running the .pl directly is also why the production introspect's
# `--skip "TAP tests not enabled"` never reaches us.
if [ "$kind" = "tap" ]; then
    # An external TAP suite may need its nodes at a specific locale/encoding
    # (pg_stat_monitor's query-length test wants a UTF-8 database; the hermetic
    # default is C, i.e. SQL_ASCII). PostgreSQL::Test::Utils deletes LC_ALL and
    # re-reads LC_CTYPE/LANG, so exporting them here re-roots the encoding initdb
    # picks for the node.
    if [ -n "$tap_locale" ]; then
        unset LC_ALL
        export LANG="$tap_locale" LC_CTYPE="$tap_locale"
    fi
    tap_out="${TEST_UNDECLARED_OUTPUTS_DIR:-$TEST_TMPDIR/out}/${suite:-tap}"
    mkdir -p "$tap_out"
    # testwrap exports TESTDATADIR/TESTLOGDIR; PostgreSQL::Test::Utils reads them
    # to place each node's datadir + logs. Point them into the undeclared outputs
    # so a failing run's clusters/logs are collected. (PostgreSQL::Test puts the
    # unix socket under its own tempdir_short, NOT here, so the long bazel path is
    # fine for data/logs.)
    export TESTDATADIR="$tap_out/data"
    export TESTLOGDIR="$tap_out/log"
    # PG <= 15's PostgreSQL::Test::Utils predates TESTDATADIR/TESTLOGDIR: it reads
    # TESTDIR and roots tmp_check (each node's basedir, holding data + logs +
    # archives) at "$TESTDIR/tmp_check", defaulting to a RELATIVE "tmp_check" when
    # unset. A relative basedir is fatal for file-shipping suites: enable_archiving
    # bakes the archive dir into archive_command/restore_command as
    # `cp "%p" "<basedir>/archives/%f"`, and the server runs that with CWD=datadir,
    # so a relative path ships the WAL to the wrong place and the standby never
    # advances (poll_query_until times out). Point TESTDIR at the (absolute)
    # collected output dir so the basedir is absolute; PG16+ ignore TESTDIR (they
    # read TESTDATADIR/TESTLOGDIR set above).
    export TESTDIR="$tap_out"
    # tempdir_short (the socket host) honours TMPDIR, and Bazel's TEST_TMPDIR is
    # too long for sun_path (107); point it at a short /tmp dir, as the regress
    # lane does for its own socket.
    TMPDIR="$(mktemp -d /tmp/tap.XXXXXX 2>/dev/null || mktemp -d)"
    export TMPDIR
    # PostgreSQL::Test::* live in the source tree (src/test/perl); a suite's own
    # helpers sit beside its tests. meson passes both as `perl -I`; we fold them
    # into PERL5LIB ahead of the closure libs (which carry IPC::Run from the test
    # sysroot + perl-base/Test::More).
    export PERL5LIB="$srcroot/src/test/perl:$srcdir${PERL5LIB:+:$PERL5LIB}"
    # PostgreSQL::Test::Cluster locates the server binaries via PATH and PG_REGRESS.
    # test_bin/ holds the install:false test helper programs a few suites run by
    # bare name (src/test/modules: test_escape, libpq_pipeline, test_json_parser_*;
    # src/interfaces/libpq/test: libpq_uri_regress, libpq_testclient;
    # src/tools/pg_bsd_indent: pg_bsd_indent); the test variant stages them there
    # (see pg_build.bzl _TEST_MODULES_CAPTURE). $CLOSURE/usr/bin trails the PATH so
    # the glibc utilities initdb shells out to (locale, for ICU/libc locale
    # enumeration) resolve without shadowing the busybox tools ahead of them.
    export PATH="$PGROOT/bin:$PGROOT/test_bin:$PATH:$CLOSURE/usr/bin"
    export PG_REGRESS="$runner"
    # Several TAP suites CREATE FUNCTION ... AS '$ENV{REGRESS_SHLIB}' to reach C
    # helpers (e.g. recovery/017_shm's wait_pid) in the regression support lib;
    # meson sets REGRESS_SHLIB to the built regress.so. pg_build captures it into
    # lib/postgresql/ (the regress lane's default --dlpath), so point the env var
    # there.
    [ -e "$PGROOT/lib/postgresql/regress.so" ] && export REGRESS_SHLIB="$PGROOT/lib/postgresql/regress.so"
    # Some suites re-tar a plain backup via $ENV{TAR} (pg_verifybackup's
    # tar-format checks, PG17+); meson sets TAR to the detected tar, and an unset
    # TAR makes the suite die on an undefined command. Prefer the closure's tar,
    # falling back to the harness bsdtar.
    if [ -x "$CLOSURE/usr/bin/tar" ]; then
        export TAR="$CLOSURE/usr/bin/tar"
    else
        export TAR="$bsdtar"
    fi
    # testwrap forwards a configure-time PG_TEST_EXTRA only when unset in the env;
    # the introspect passes it empty, so networked/optional groups (kerberos, ssl,
    # ldap, oauth) stay OFF. We mirror that by leaving PG_TEST_EXTRA unset.
    # Build-config gates the .pl read (with_ldap, with_ssl, enable_injection_points,
    # ...), threaded verbatim from the introspect TAP entry env (per option set, via
    # --tap-env) so a `use warnings FATAL` read of an absent gate cannot abort the
    # script and a suite's own skip logic matches the build. Mirrors the env that
    # src/tools/testwrap inherits from the meson build.
    # shellcheck disable=SC2086,SC2163  # word-split intended; each token is one
    # NAME=VALUE, which `export` assigns directly (SC2163's name-only read is wrong).
    for __kv in $tap_env_args; do export "$__kv"; done
    cd "$srcdir" || { echo "ERROR: tap srcdir not found: $srcdir" >&2; exit 1; }
    echo "== tap suite=${suite:-?} v=${version:-?}/${flavor:-?}/${optset:-?} srcdir=$srcdir ==" >&2
    perl_bin="$CLOSURE/usr/bin/perl"
    [ -x "$perl_bin" ] || perl_bin=perl
    rc=0
    found=0
    # A per-.pl target runs just the named file; without --tap-file, every
    # t/*.pl runs. `set --` lets us iterate a quoted list for
    # both shapes (the args were already consumed by the parse loop above).
    if [ -n "$tap_file" ]; then
        set -- "$srcdir/t/$tap_file.pl"
    else
        set -- "$srcdir"/t/*.pl
    fi
    for pl in "$@"; do
        [ -e "$pl" ] || continue
        found=1
        name="$(basename "$pl" .pl)"
        echo "== tap: $name.pl ==" >&2
        # PostgreSQL::Test::Utils redirects the .pl's stdout+stderr into
        # $TESTLOGDIR/regress_log_<name>; on failure surface it (the regress lane
        # likewise dumps regression.diffs) so the cause is visible in the test log.
        if ! "$perl_bin" "$pl"; then
            rc=1
            echo "== regress_log $name (perl failed) ==" >&2
            # PG16 writes regress_log_<name> under TESTLOGDIR ($tap_out/log); PG15
            # under $tap_out/tmp_check/log (TESTDIR). Surface it wherever it landed.
            find "$tap_out" -name "regress_log_$name" -exec cat {} \; >&2 2>/dev/null || true
        fi
    done
    # Bazel collects $tap_out after the sandbox is torn down and rejects symlinks
    # that then dangle. A temp cluster built with a separate WAL or tablespace dir
    # (initdb --waldir, pg_basebackup -T, tablespace tests) leaves a pg_wal/<oid>
    # link pointing at an absolute /execroot sandbox path; that path is gone once
    # the sandbox is torn down even though its in-tree copy is collected, so the
    # link dangles at validation. Drop every absolute-target link (it cannot
    # survive teardown) and every already-dangling relative one, leaving the
    # datadirs + server logs collectable for post-failure debugging.
    find "$tap_out" -type l 2>/dev/null | while read -r __l; do
        case "$(readlink "$__l" 2>/dev/null)" in
            /*) rm -f "$__l" ;;
            *) [ -e "$__l" ] || rm -f "$__l" ;;
        esac
    done
    if [ "$found" != 1 ]; then
        echo "SKIP: no t/*.pl matched under $srcdir (suite=$suite, tap_file=${tap_file:-*})" >&2
        exit 0
    fi
    exit "$rc"
fi

# ---- oracle-mode initdb template (IvorySQL) ----
# pg_regress --temp-instance clones $INITDB_TEMPLATE only when NOT given
# --no-locale (else it runs its own initdb -m pg, the wrong mode). So for an
# oracle-mode suite, build the template here with initdb -m oracle [-C normal]
# and export INITDB_TEMPLATE; the codegen omits --no-locale for oracle so the
# clone is honored. C locale is baked via initdb's OWN --no-locale + the ambient
# LC_ALL=C. The mode lives in the cloned cluster, so this is binary-agnostic.
if [ "$initdb_mode" = "oracle" ]; then
  ORA_TEMPLATE="$TEST_TMPDIR/initdb-template-oracle"
  rm -rf "$ORA_TEMPLATE"
  ora_initdb_args="--auth=trust --no-sync --no-instructions --lc-messages=C --no-locale -m oracle"
  [ -n "$initdb_compat" ] && ora_initdb_args="$ora_initdb_args -C $initdb_compat"
  echo "== building oracle-mode initdb template ($ora_initdb_args) ==" >&2
  # shellcheck disable=SC2086  # intentional word-split of the assembled flags
  if ! "$PGROOT/bin/initdb" $ora_initdb_args "$ORA_TEMPLATE" > "$TEST_TMPDIR/initdb-template.log" 2>&1; then
    echo "ERROR: oracle-mode initdb failed; see below" >&2
    cat "$TEST_TMPDIR/initdb-template.log" >&2 || true
    exit 1
  fi
  export INITDB_TEMPLATE="$ORA_TEMPLATE"
fi

# ---- invocation ----
OUT="${TEST_UNDECLARED_OUTPUTS_DIR:-$TEST_TMPDIR/out}/${suite:-$kind}"
mkdir -p "$OUT"

# ---- external regress: upstream's working directory, made writable ----
# `make installcheck` runs pg_regress from the extension's source ROOT, with
# --inputdir naming a subdir of it, so a test's relative paths are rooted at that
# root and not at the suite dir: age's `\! cp -r regress/age_load/data ...` reads
# through it, and pgvector's `\copy ... 'results/vector.bin'` writes into the
# `results/` pg_regress creates beside it.
#
# Neither resolves here as-is. Our source root is a read-only runfiles tree, and
# --outputdir points somewhere else entirely so Bazel can collect a failure's
# diffs. So mirror the root entry by entry as symlinks into a writable dir, point
# its `results` at the real outputdir, and run from there: relative reads reach
# the source, relative writes land where they are collectable, and the suite sees
# the layout its author wrote it against.
if [ -n "$ext_srcdir" ] && [ "$kind" = "regress" ]; then
  EXTROOT="$TEST_TMPDIR/extroot-${suite:-$kind}"
  rm -rf "$EXTROOT"
  # pg_regress creates <outputdir>/results itself, but only if absent, so
  # pre-creating it to hang the symlink off is safe.
  mkdir -p "$EXTROOT" "$OUT/results"
  for __e in "$ext_srcdir"/*; do
    [ -e "$__e" ] || continue
    case "$(basename "$__e")" in
      results) ;;
      *) ln -sfn "$__e" "$EXTROOT/" ;;
    esac
  done
  ln -sfn "$OUT/results" "$EXTROOT/results"
  run_cwd="$EXTROOT"

  # A suite whose upstream --temp-instance sits inside the source tree (age's
  # `regress/instance`) has tests that name the datadir by that relative path,
  # because a backend resolves a relative path against its PGDATA: age_load
  # copies its CSVs to `regress/instance/data/age_load` and then loads
  # `age_load/countries.csv`. So put the instance exactly where upstream puts it.
  # Each mirrored component along the way has to become a real directory first
  # (nothing can be written through a symlink to the read-only source), with the
  # source's own entries re-linked beneath it.
  if [ -n "$ext_temp_instance" ]; then
    __dir="$EXTROOT"
    __src="$ext_srcdir"
    __rest="$ext_temp_instance"
    while [ -n "$__rest" ]; do
      __comp="${__rest%%/*}"
      case "$__rest" in
        */*) __rest="${__rest#*/}" ;;
        *) __rest="" ;;
      esac
      [ -n "$__comp" ] || continue
      __src="$__src/$__comp"
      if [ -L "$__dir/$__comp" ]; then
        rm -f "$__dir/$__comp"
        mkdir -p "$__dir/$__comp"
        for __e in "$__src"/*; do
          [ -e "$__e" ] || continue
          ln -sfn "$__e" "$__dir/$__comp/"
        done
      else
        mkdir -p "$__dir/$__comp"
      fi
      __dir="$__dir/$__comp"
    done
    # pg_regress rmtree()s an existing --temp-instance and recreates it, so
    # handing it a directory is fine; it is the writable PARENT that matters.
    ext_temp_instance_abs="$__dir"
  fi
fi

TMPINST="${ext_temp_instance_abs:-$TEST_TMPDIR/inst-${suite:-$kind}}"
# Short socket dir: the runfiles/TEST_TMPDIR paths exceed sun_path (107).
SOCK="$(mktemp -d /tmp/pgr.XXXXXX 2>/dev/null || mktemp -d)"

set -- \
  --bindir="$PGROOT/bin" \
  --inputdir="$srcdir" \
  --outputdir="$OUT" \
  --temp-instance="$TMPINST" \
  --port=5432 \
  --dbname="$dbname"
# --expecteddir exists only in PG16+ pg_regress (older keeps `expected/` under
# --inputdir). Detect it from the binary, not the version string: flavor
# versions (e.g. openHalo's "1beta1", which is the PG14 line) do not map to a PG
# version number, so a numeric compare misfires. `pg_regress --help` advertises
# the flag iff the binary supports it (the closure is populated by here, so the
# dynamic binary runs).
# PG16+ reads expected/ via --expecteddir; point it at the source tree's
# expected/ so it resolves regardless of where <inputdir> ends up.
expecteddir="$srcdir"
# An external suite may keep expected/ outside its --inputdir (pg_qualstats: sql
# under test/, expected/ at the source root); --ext-expecteddir repoints it,
# relative to --ext-srcdir ("." = the source root).
if [ -n "$ext_expecteddir" ] && [ -n "$ext_srcdir" ]; then
  case "$ext_expecteddir" in
    .) expecteddir="$ext_srcdir" ;;
    *) expecteddir="$ext_srcdir/$ext_expecteddir" ;;
  esac
fi
if "$runner" --help 2>&1 | grep -q -- '--expecteddir'; then
  set -- "$@" --expecteddir="$expecteddir"
fi
# PG<=14 pg_regress (the openHalo base) does NOT create the @testtablespace@
# dir on its own: it gates that on --make-testtablespace-dir (default off), so
# the core `tablespace` suite's CREATE TABLESPACE ... LOCATION '@testtablespace@'
# fails "directory does not exist" outside a make/meson run. PG>=15 dropped the
# flag (it uses in-place tablespaces, LOCATION ''). Pass it iff the runner
# advertises it (same self-detect as --expecteddir above).
if "$runner" --help 2>&1 | grep -q -- '--make-testtablespace-dir'; then
  set -- "$@" --make-testtablespace-dir
fi
# --encoding / --no-locale are NOT decided here: the codegen threads each suite's
# exact pg_regress value-flags (--encoding, --no-locale, --load-extension,
# --create-role) through --regress-opt, so they are appended verbatim below. The
# harness stays a faithful executor of the introspect cmd rather than re-deriving
# locale/encoding policy. (Oracle mode's C locale is baked into its template; the
# codegen omits --no-locale for it.)
# --temp-config appends a postgresql.conf overlay to the temp instance (e.g.
# shared_preload_libraries for pg_stat_statements, wal_level for test_decoding).
[ -n "$temp_config" ] && set -- "$@" --temp-config="$temp_config"
# shellcheck disable=SC2086  # intentional word-split: each --regress-opt is one token
[ -n "$regress_opts" ] && set -- "$@" $regress_opts
[ -n "$dlpath" ] && set -- "$@" --dlpath="$dlpath"
[ -n "$max_conc" ] && set -- "$@" --max-concurrent-tests="$max_conc"

if [ -n "$schedule" ]; then
  sched_path="$srcdir/$schedule"
  # Drop known fork-divergent specs from a schedule-driven suite at run time.
  # The codegen emits one target for the whole schedule and cannot remove a
  # single test, so when --exclude-tests is given the harness copies the
  # schedule and strips those specs: remove each name as a whole word from every
  # `test:` line, then delete any `test:` line left with no specs (isolation
  # schedules list one spec per line; a multi-spec parallel_schedule line just
  # loses the token). Every other test still runs. Motivating case: openHalo
  # isolation `timeouts`, whose lock_timeout divergence hangs that one spec.
  if [ -n "$exclude_tests" ]; then
    filtered="$TEST_TMPDIR/schedule-${suite:-$kind}"
    cp "$sched_path" "$filtered"
    # shellcheck disable=SC2086  # intentional word-split: space-separated names
    for t in $exclude_tests; do
      sed -i -E -e "/^test:/ s/(^|[[:space:]])$t([[:space:]]|\$)/\1\2/g" \
        -e "/^test:[[:space:]]*\$/d" "$filtered"
    done
    echo "   excluded from schedule: $exclude_tests" >&2
    sched_path="$filtered"
  fi
  set -- "$@" --schedule="$sched_path"
elif [ -n "$tests" ]; then
  # shellcheck disable=SC2086
  set -- "$@" $tests
else
  echo "ERROR: neither --schedule nor --tests given for suite=$suite" >&2
  exit 1
fi

echo "== ${kind} suite=${suite:-?} v=${version:-?}/${flavor:-?}/${optset:-?} ==" >&2
echo "   runner=$runner" >&2
echo "   srcdir=$srcdir sock=$SOCK dlpath=${dlpath:-<none>} ==" >&2

# contrib `\copy` uses paths relative to the suite dir; outputdir/temp-instance/
# socket are absolute, so changing CWD is safe.
if [ -n "$run_cwd" ]; then
  cd "$run_cwd"
fi

set +e
# PGHOST/PGPORT: the temp instance listens only on the $SOCK unix socket; export
# them so pg_regress's sessions AND the inner libpq loopback connections that
# postgres_fdw/dblink open (no host -> default socket dir) reach this instance.
PGHOST="$SOCK" PGPORT=5432 PG_REGRESS_SOCK_DIR="$SOCK" "$runner" "$@" >&2 2>&1
rc=$?
set -e

# Collect artifacts for Bazel's outputs.zip.
if [ -n "${TEST_UNDECLARED_OUTPUTS_DIR:-}" ]; then
  cp -f "$OUT/regression.diffs" "$TEST_UNDECLARED_OUTPUTS_DIR/" 2>/dev/null || true
  cp -f "$OUT/regression.out" "$TEST_UNDECLARED_OUTPUTS_DIR/" 2>/dev/null || true
fi

# Accept a known fork golden diff that is PURELY cosmetic psql table rendering:
# leading + trailing whitespace (psql CENTERS column headers and pads cells, so
# a column-width change shifts both) and separator dash/plus width. NO data
# content differs. The multiset of normalized removed vs added diff lines must
# be EQUAL: a real difference is a content line that does not normalize away, so
# the multisets stay unequal and the failure stands. Safe because it is opt-in
# per suite via --golden-cosmetic (e.g. openHalo postgres_fdw, whose EXPLAIN
# QUERY PLAN column renders at a different width than upstream).
if [ "$rc" -ne 0 ] && [ -n "$golden_cosmetic" ] && [ -s "$OUT/regression.diffs" ]; then
  # drop the diff marker; strip leading + trailing whitespace; collapse a
  # separator line (only dashes/pluses) to a constant so its width is ignored.
  _cosm='s/^.//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/^[-+]{3,}$/SEP/'
  removed="$(grep '^-' "$OUT/regression.diffs" | grep -v '^--- ' | sed -E "$_cosm" | sort)"
  added="$(grep '^+' "$OUT/regression.diffs" | grep -v '^+++ ' | sed -E "$_cosm" | sort)"
  if [ "$removed" = "$added" ]; then
    echo "== golden-cosmetic: accepted suite=${suite:-$kind} (psql table-rendering diff only) ==" >&2
    rc=0
  fi
fi

if [ "$rc" -ne 0 ]; then
  echo "== regression.diffs (rc=$rc) ==" >&2
  cat "$OUT/regression.diffs" >&2 2>/dev/null || echo "(no regression.diffs)" >&2
  exit "$rc"
fi
echo "OK: $kind ${suite:-} passed" >&2
