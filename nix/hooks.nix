# The pre-commit hooks, defined in Nix and run by prek.
#
# Entering the dev shell links .pre-commit-config.yaml to the config this file
# generates in the Nix store. Every hook calls its tool by store path, so
# flake.lock pins each version, and a commit made outside the shell still runs
# the same tools.
{ pkgs, git-hooks, src }:
let
  lib = pkgs.lib;

  # The dev shell is built from these files. A checkout that changes them
  # leaves the linked config behind, so the first hook compares their hash.
  shellInputs = [ "flake.nix" "flake.lock" "bazel.nix" "hooks.nix" ];
  shellPaths = map (f: "nix/${f}") shellInputs;
  shellHash = builtins.hashString "sha256"
    (lib.concatMapStrings (f: builtins.readFile (src + "/${f}")) shellInputs);

  # Stardoc writes these pages; their diff tests check them.
  generatedDocs = "^build/(.*/)?docs/.*/.*\\.md$";

  # The Bazel hooks run inside the dev container (see build/docker).
  bazelAllModules = command: {
    enable = true;
    entry = "make -C build/docker exec-image RUN_MODE=-i EXEC_CMD=/src/repo/.pre-commit-hooks/bazel-all-modules.sh";
    args = [ "EXEC_ARGS=${command}" ];
    language = "system";
    files = "^build/";
    pass_filenames = false;
  };

  buildifier = "${pkgs.bazel-buildtools}/bin/buildifier";
  buildifierFiles = "^(.*/)?(.*\\.bzl|.*\\.bazel|BUILD|WORKSPACE)$";

  checks = {
    yamlfmt.enable = true;

    typos = {
      enable = true;
      settings.configPath = ".typos.toml";
      # Upstream text as shipped, typos and all.
      excludes = [
        "^\\.typos\\.toml$"
        "^build/catalog/(extensions/)?[^/]+/(metadata/|about\\.json$)"
      ];
    };

    commitizen.enable = true;
    gitlint.enable = true;

    # The messages of the commits a push sends, which commit-msg never saw
    # when a rebase or `git commit-tree` wrote them. prek passes the range in
    # PRE_COMMIT_FROM_REF and PRE_COMMIT_TO_REF.
    gitlint-pushed = {
      enable = true;
      name = "gitlint, pushed commits";
      entry = toString (pkgs.writeShellScript "gitlint-pushed" ''
        exec ${pkgs.gitlint}/bin/gitlint --commits "$PRE_COMMIT_FROM_REF..$PRE_COMMIT_TO_REF"
      '');
      always_run = true;
      pass_filenames = false;
      stages = [ "pre-push" ];
    };
    commitizen-pushed = {
      enable = true;
      name = "commitizen check, pushed commits";
      entry = toString (pkgs.writeShellScript "commitizen-pushed" ''
        exec ${pkgs.commitizen}/bin/cz check --rev-range "$PRE_COMMIT_FROM_REF..$PRE_COMMIT_TO_REF"
      '');
      always_run = true;
      pass_filenames = false;
      stages = [ "pre-push" ];
    };

    markdownlint = {
      enable = true;
      # The repo's .markdownlint.yaml, rather than settings from here.
      entry = lib.mkForce "${pkgs.markdownlint-cli}/bin/markdownlint --fix";
      excludes = [ generatedDocs ];
    };

    action-validator.enable = true;
    actionlint.enable = true;

    ruff = {
      enable = true;
      entry = lib.mkForce "${pkgs.ruff}/bin/ruff check --force-exclude --config .ruff.toml --fix";
    };
    ruff-format = {
      enable = true;
      entry = lib.mkForce "${pkgs.ruff}/bin/ruff format --force-exclude --config .ruff.toml";
    };

    shellcheck = {
      enable = true;
      args = [ "--enable=all" ];
    };

    checkmake.enable = true;

    hadolint = {
      enable = true;
      files = lib.mkForce "(^|/)Dockerfile(\\.[^/]*)?$";
    };

    bzl-docstring-lint = {
      enable = true;
      name = "bzl-docstring-lint";
      entry = ".pre-commit-hooks/bzl-docstring-lint.py";
      args = [ "--fix" ];
      language = "system";
      files = "\\.(bzl|bazel)$";
      before = [ "buildifier" ];
    };

    bazel-hermetic-import = {
      enable = true;
      name = "every Bazel module imports the hermetic sandbox";
      entry = ".pre-commit-hooks/bazel-hermetic-import.sh";
      language = "system";
      pass_filenames = false;
      files = "^build/(.*/)?(MODULE\\.bazel|\\.bazelrc[^/]*)$";
    };

    buildifier = {
      enable = true;
      name = "buildifier";
      entry = "${buildifier} -mode=fix -lint=fix --warnings=all";
      files = buildifierFiles;
      before = [ "buildifier-lint" ];
    };
    buildifier-lint = {
      enable = true;
      name = "buildifier-lint";
      entry = "${buildifier} -mode=diff -lint=warn --warnings=all";
      files = buildifierFiles;
    };

    jsonnetfmt = {
      enable = true;
      name = "jsonnetfmt";
      entry = "${pkgs.jsonnet}/bin/jsonnetfmt -i";
      files = "\\.(jsonnet|libsonnet)$";
    };

    # Each flavor's introspect JSONs against its repo.json. It runs on every
    # commit: the excludes below keep the JSONs out of every file list.
    introspect-coverage = {
      enable = true;
      name = "introspect-coverage";
      entry = ".pre-commit-hooks/introspect-coverage.sh";
      args = [ "${pkgs.jq}/bin/jq" ];
      language = "system";
      always_run = true;
      pass_filenames = false;
    };

    # `--strict` fails a module on a stale apt lock, live resolution or
    # use_repo drift.
    bazel-query = bazelAllModules "--strict query //..." // { name = "bazel-query"; };
    bazel-analyze = bazelAllModules "build --nobuild //..." // {
      name = "bazel-analyze";
      stages = [ "manual" ];
    };
    bazel-test-all = bazelAllModules "test //..." // {
      name = "bazel-test-all";
      stages = [ "manual" ];
    };
  };
in
git-hooks.lib.${pkgs.stdenv.hostPlatform.system}.run {
  inherit src;
  package = pkgs.prek;
  default_stages = [ "pre-commit" ];

  excludes = [
    ".*\\.(patch|diff)$"
    ".*\\.lock$"
    ".*/introspect/.*\\.json$"
    "rbe/auth/.*\\.json$"
  ];

  # prek runs the pre-commit-hooks checks natively (in Rust), but only for
  # the `builtin` repo. git-hooks.nix writes only a local repo, so the
  # builtin one goes in through rawConfig, after it.
  rawConfig.repos = [
    {
      repo = "builtin";
      hooks = [
        { id = "check-case-conflict"; }
        { id = "check-executables-have-shebangs"; }
        { id = "check-json"; }
        { id = "check-merge-conflict"; }
        { id = "check-shebang-scripts-are-executable"; }
        { id = "check-symlinks"; }
        { id = "check-toml"; }
        {
          id = "check-yaml";
          args = [ "--allow-multiple-documents" ];
        }
        { id = "detect-private-key"; }
        {
          id = "end-of-file-fixer";
          exclude = generatedDocs;
        }
        { id = "mixed-line-ending"; }
        {
          id = "pretty-format-json";
          name = "format JSON, key order kept";
          args = [ "--autofix" "--indent" "2" "--no-sort-keys" "--no-ensure-ascii" ];
          exclude = "^build/catalog/extensions/(index\\.json|contrib/|[^/]+/metadata/)";
        }
        {
          id = "pretty-format-json";
          name = "format JSON, keys sorted";
          args = [ "--autofix" "--indent" "2" "--no-ensure-ascii" ];
          files = "^build/catalog/extensions/(index\\.json|contrib/|[^/]+/metadata/)";
        }
        {
          id = "trailing-whitespace";
          args = [ "--markdown-linebreak-ext=md" ];
        }
      ];
    }
  ];

  hooks = checks // {
    # First at every stage, and the run stops here when it fails.
    shell-fresh = {
      enable = true;
      name = "the dev shell matches the checkout";
      entry = toString (pkgs.writeShellScript "shell-fresh" ''
        hash=$(${pkgs.coreutils}/bin/cat ${toString shellPaths} | ${pkgs.coreutils}/bin/sha256sum)
        [[ "''${hash%% *}" == ${shellHash} ]] && exit 0
        echo "${toString shellPaths} changed since the dev shell started: reload it." >&2
        exit 1
      '');
      always_run = true;
      pass_filenames = false;
      fail_fast = true;
      stages = [ "pre-commit" "commit-msg" "pre-push" ];
      before = lib.attrNames checks;
    };
  };
}
