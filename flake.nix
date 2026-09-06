{
  description = "git-pr-sync: sync GitHub PR metadata into native Git config";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};

        # Runtime tools the writer script shells out to. The offline
        # readers only ever need git and coreutils.
        writerDeps = [ pkgs.git pkgs.gh pkgs.jq pkgs.coreutils ];
        readerDeps = [ pkgs.git pkgs.coreutils ];

        meta = with pkgs.lib; {
          description = "Synchronize GitHub PR metadata into native Git config";
          license = licenses.mit;
          maintainers = [ ];
        };
      in
      {
        # --- packages ---------------------------------------------------

        packages.default = self.packages.${system}.git-pr-sync;

        packages.git-pr-sync = pkgs.stdenv.mkDerivation {
          pname = "git-pr-sync";
          version = "0.1.0";
          src = ./.;
          nativeBuildInputs = [ pkgs.makeWrapper ];
          installPhase = ''
            mkdir -p $out/bin
            install -m 755 git-pr-sync $out/bin/git-pr-sync
            wrapProgram $out/bin/git-pr-sync \
              --prefix PATH : ${pkgs.lib.makeBinPath writerDeps}
          '';
          meta = meta // {
            mainProgram = "git-pr-sync";
          };
        };

        packages.git-scripts = pkgs.stdenv.mkDerivation {
          pname = "git-scripts";
          version = "0.1.0";
          src = ./.;
          nativeBuildInputs = [ pkgs.makeWrapper ];
          installPhase = ''
            mkdir -p $out/bin
            install -m 755 git-pr-sync $out/bin/git-pr-sync
            install -m 755 get-pr-base $out/bin/get-pr-base
            install -m 755 get-pr-number $out/bin/get-pr-number
            wrapProgram $out/bin/git-pr-sync \
              --prefix PATH : ${pkgs.lib.makeBinPath writerDeps}
            wrapProgram $out/bin/get-pr-base \
              --prefix PATH : ${pkgs.lib.makeBinPath readerDeps}
            wrapProgram $out/bin/get-pr-number \
              --prefix PATH : ${pkgs.lib.makeBinPath readerDeps}
          '';
          meta = meta // {
            description = "Git PR metadata sync and reader utilities";
          };
        };

        # --- checks -----------------------------------------------------

        # Full shell integration suite. The test script is self-contained:
        # it builds throwaway git repositories under mktemp and mocks `gh`,
        # so no network access is required. The source tree is copied to a
        # writable directory because the harness locates the scripts
        # relative to its own file.
        checks.shell-tests = pkgs.runCommand "git-pr-sync-shell-tests"
          {
            nativeBuildInputs = [ pkgs.bash ] ++ writerDeps;
          }
          ''
            cp -r ${./.} src
            chmod -R u+w src
            bash src/tests/test_pr_scripts.sh
            touch $out
          '';
      });
}
