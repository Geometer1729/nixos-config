{ flake, ... }:
final: prev:
{
  # HACK: nixpkgs 26.11 marks taskopen 2.0.3 broken: it uses Nim's std/re, which needs
  # pcre v1, and nixpkgs removed pcre. Upstream master replaced std/re with the
  # pure-Nim `regex` package (555e2716, May 2026) but hasn't tagged a release,
  # so build master from the `taskopen` flake input.
  # Upstream: https://codeberg.org/jschlatow/taskopen/commit/555e27161057b38b5d30c1d9e2b0778d66b93622
  # Remove when: nixpkgs' taskopen is newer than 2.0.3 and not broken (the warning
  # below fires); then drop this overlay, the `taskopen` input and lock.json.
  #
  # lock.json pins the Nim dependencies by hand: regex (taskopen.nimble needs
  # >= 0.19.0) and unicodedb (regex's only dependency); nim_lk picked regex
  # 0.8.1 here. If master's `requires` change (the build fails with "cannot
  # open file"), add or bump entries: a tag's commit, and the sha256 from
  # `nix-prefetch-url --unpack <github archive url of that commit>`.
  taskopen =
    final.lib.warnIf (final.lib.versionOlder "2.0.3" prev.taskopen.version && !prev.taskopen.meta.broken)
      "nixpkgs taskopen is ${prev.taskopen.version}; drop overlays/taskopen and the taskopen flake input"
      (final.buildNimPackage rec {
        pname = "taskopen";
        version = "2.0.3-unstable-${builtins.substring 0 8 flake.inputs.taskopen.lastModifiedDate}";
        src = flake.inputs.taskopen;
        lockFile = ./lock.json;

        # The Makefile's `nim c` would run `nimble setup` (a fetch) and doesn't
        # see buildNimPackage's --path flags for lock.json, so compile here
        # with the Makefile's defines; `make install` then finds the binary.
        # The flags are --path:"…", quoted for nim_builder's shell; drop the quotes.
        buildPhase = ''
          runHook preBuild
          nim c "''${nimFlags[@]//\"/}" -d:version:${version} -d:release \
            -d:pathext:"$out/share/taskopen/scripts" -d:editor:vim -d:open:xdg-open \
            --outdir:./ src/taskopen.nim
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          make PREFIX=$out install
          runHook postInstall
        '';

        meta = {
          description = "Script for taking notes and open urls with taskwarrior";
          homepage = "https://codeberg.org/jschlatow/taskopen";
          license = final.lib.licenses.gpl2Plus;
          mainProgram = "taskopen";
        };
      });
}
