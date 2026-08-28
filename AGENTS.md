# AGENTS.md

PostgreSQL and its extensions, built with Bazel. Code map: `ARCHITECTURE.md`.
Catalog data (`build/catalog/`): read `build/catalog/AGENTS.md` first.

## Environment

<!-- markdownlint-capture -->
<!-- markdownlint-disable MD013 -->
- Git: inside the Nix dev shell, whose tools the hooks run. direnv loads it from
  `nix/` (`.envrc`); without direnv: `nix develop path:./nix --command bash -c 'git commit ...'`
- Bazel: only in the dev container, as `postgres`.
  `docker exec -u postgres "bzlsndbx-monogres_$(uname -m)" bazel ...`
  - Workdir `/src/workspace` is `build/`. Each directory with a `MODULE.bazel` is
    its own workspace: `-w /src/workspace/<dir>`. Never `-w /src/repo/build`.
  - Start it with `run-image` only: the Linux sandbox needs the `--privileged`
    it passes.
    `nix develop path:./nix --command bash -c 'make -C build/docker run-image USE_CACHE=true DETACHED=true'`
  - It runs the image of the active Debian release (`RELEASE` in
    `build/MODULE.bazel`). After a release change, restart it.
- Hermetic: every build runs in an empty chroot, and `tools/bazel` adds the
  host arch's loader. Never disable it. `execvp(...): No such file or directory`
  means the chroot lacks a program or its interpreter: the mounts are in
  `build/.bazelrc.hermetic`.
- Sandbox: it needs an unprivileged user namespace. Ubuntu 24.04+ denies
  one (`kernel.apparmor_restrict_unprivileged_userns=1`), and Bazel then stops
  with "no strategy with that identifier was registered". Fix it on the host:
  `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`, persisted in
  `/etc/sysctl.d/`, then `bazel shutdown`: Bazel probes the sandbox once per
  server start. `docker exec --privileged` gives a non-root user nothing, and
  `initdb` refuses to run as root.
- Download proxy: optional, Docker only. See `build/.bazel_downloader.cfg.user.tmpl`.
  Each workspace that opts in needs its own copy.
<!-- markdownlint-restore -->

## Validation

Cheapest first. Run `prek` in the dev shell and `bazel` in the container.

<!-- markdownlint-capture -->
<!-- markdownlint-disable MD013 -->
1. Lint: `prek run --all-files`. Its `bazel-query` hook needs the container.
   One hook: `prek run <hook> --all-files`.
2. Unit: `bazel test //tests/...`, scoped to the change, e.g.
   `//tests/monoext/private/base/...`. `starlark_utils` is its own module:
   `bazel test //...` with `-w /src/workspace/starlark_utils`.
3. Analysis, all modules: `prek run bazel-analyze --all-files`.
4. Integration: `bazel test //...` with `-w /src/workspace/examples` (minutes).
   Invariants only (seconds):
   `bazel test --test_size_filters=small,medium -- //... -//private/test/...`.
5. Tests, all modules: `prek run bazel-test-all --all-files`.
6. PG build changes: the suites of every affected version, e.g.
   `bazel test @pg//18.1/full/tests/...`.
7. Full matrix (1h+): never run it; remind the user. `bazel build //...` builds
   the matrix; `bazel test //...` builds tests only.
<!-- markdownlint-restore -->

Manual-stage hooks run only when named and given `--all-files`.

## Rules

- Don't edit under `build/` while Bazel runs: repo rules cache a torn snapshot.
- Never `git clean`: ignored `*.user` files hold local config. Stage named
  paths only. Never pass `--no-verify`.
- No clones of other repos inside the worktree: prek loads their hooks.
- Root `MODULE.bazel` overrides don't propagate: mirror them in
  `build/examples/MODULE.bazel`.
- A genrule `cmd` expands `$(...)` inside shell comments too.
- Build PATH-like env vars (`PATH`, `LD_LIBRARY_PATH`, ...) from arrays.
- Starlark codegen uses `starlark_utils`, not string templates. Read
  `build/starlark_utils/docs/CODEGEN_GUIDE.md` first.
- Commits: Conventional Commits; `chore` is for generated data, patches and
  config only. Prose: Google developer style, present state only, no Unicode
  dashes.
