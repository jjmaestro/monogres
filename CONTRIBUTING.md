# 💡 Contributing

Please feel free to open [issues] and [PRs], contributions are always welcome!

## 🛠️ Development Setup

The dev shell, a Nix flake in `nix/`, has every tool the hooks and the build
need. [direnv] loads it when the user enters the repo: `.envrc` runs
`use flake path:./nix`. Without direnv, run `nix develop path:./nix`.

### ✅ Hooks

`nix/hooks.nix` defines the hooks, and [prek] runs them. Entering the dev
shell installs them and links `.pre-commit-config.yaml` to the config they
generate. Each hook calls its tool from the Nix store, so `nix/flake.lock`
pins every version.

The first hook checks that the dev shell matches the checkout. A checkout that
changes `nix/` leaves the linked config behind, so the hook stops the run:
reload the shell (`direnv reload`) and try again.

These checks run, from the cheapest:

1. On every commit, the formatters and linters check the staged files. To run
   them on every file: `prek run --all-files`.
2. Each commit message must follow [Conventional Commits] (commitizen). gitlint
   caps the title at 100 characters and body lines at 72; a URL in a
   `References:` trailer may run longer.
3. Before a push, the same linters check the message of every commit the push
   sends. A rebase writes messages that no commit hook saw.
4. The Bazel hooks run in the dev container, so keep one running
   (`make -C build/docker run-image USE_CACHE=true DETACHED=true`).
   `bazel-query` loads every module on each commit that touches `build/`.
   `prek run bazel-analyze --all-files` also analyzes them, and
   `prek run bazel-test-all --all-files` runs every test.

CI runs the same hooks in the same dev shell, on pull requests and on pushes
to any branch except `wip/**`. On a pull request it also checks the messages
of the request's commits.

### 🧱 Building

This project is built with [Bazel], from `build/` (see
[`build/README.md`](build/README.md)).
Every build runs in a hermetic sandbox that needs the dev container (see
[`build/docker/README.md`](build/docker/README.md)), so Bazel runs there:

```sh
make -C build/docker run-image USE_CACHE=true DETACHED=true
make -C build/docker exec-image EXEC_CMD=bazel EXEC_ARGS="test //..."
```

`bazel test` builds only the tests and what they depend on.
`--config=build-all` builds every target as well: the whole Postgres version,
option set and extension matrix, which takes hours.

[Bazel]: https://bazel.build
[Conventional Commits]: https://www.conventionalcommits.org
[direnv]: https://direnv.net
[issues]: ../../issues
[prek]: https://github.com/j178/prek
[PRs]: ../../pulls
