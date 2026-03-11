{
  description = "monogres development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, git-hooks, ... }:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
    in
    {
      devShells = forAllSystems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          build = import ./bazel.nix { inherit pkgs; };
          hooks = import ./hooks.nix { inherit pkgs git-hooks; src = ./.; };
        in
        {
          default = pkgs.mkShell {
            packages = build.packages ++ (with pkgs; [
              prek
              python314
              hadolint
              jsonnet
              uv
            ]);

            env = build.env;

            shellHook = ''
              export UV_PYTHON="$(command -v python3)"
              export UV_NO_MANAGED_PYTHON=1
              export SSL_CERT_FILE="${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
              ${hooks.shellHook}
            '';
          };
        }
      );
    };
}
