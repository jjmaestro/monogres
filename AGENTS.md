# AGENTS.md

PostgreSQL and its extensions, built with Bazel.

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
- Download proxy: optional, Docker only. See `build/.bazel_downloader.cfg.user.tmpl`.
  Each workspace that opts in needs its own copy.
<!-- markdownlint-restore -->

## Validation

Cheapest first. Run `prek` in the dev shell and `bazel` in the container.

<!-- markdownlint-capture -->
<!-- markdownlint-disable MD013 -->
1. Lint (seconds, on the host): `prek run --all-files`.
   One hook: `prek run <hook> --all-files`.
2. Integration: `bazel test //...` with `-w /src/workspace/examples` (minutes).
3. Full matrix (1h+): never run it; remind the user. `bazel build //...` and
   `bazel test //...` in `build/` both build every target.
<!-- markdownlint-restore -->

## Rules

- Don't edit under `build/` while Bazel runs: repo rules cache a torn snapshot.
- Never `git clean`: ignored `*.user` files hold local config. Stage named
  paths only. Never pass `--no-verify`.
- No clones of other repos inside the worktree: prek loads their hooks.
- Root `MODULE.bazel` overrides don't propagate: mirror them in
  `build/examples/MODULE.bazel`.
- A genrule `cmd` expands `$(...)` inside shell comments too.
- Build PATH-like env vars (`PATH`, `LD_LIBRARY_PATH`, ...) from arrays.
- Commits: Conventional Commits; `chore` is for generated data, patches and
  config only. Prose: Google developer style, present state only, no Unicode
  dashes.
