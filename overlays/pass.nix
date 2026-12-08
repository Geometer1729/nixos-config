_:
final: prev: {
  # HACK: pass 1.7.4 copies to the Wayland clipboard without `wl-copy --sensitive`, the
  # wl-clipboard 2.3 hint clipboard history tools honor. Upstream master passes it since
  # 2026-10-27, unreleased after 1.7.4.
  # Upstream: https://git.zx2c4.com/password-store/commit/?id=d0bb90916fb000ba242cb94e74bbe2a45e36548a
  # Remove when: nixpkgs' pass is newer than 1.7.4 (--replace-fail then fails the build).
  #
  # pass-wayland derives from pass, so patch the base package for all variants.
  pass = final.lib.warnIf (final.lib.versionOlder "1.7.4" prev.pass.version)
    "nixpkgs pass is ${prev.pass.version}: drop overlays/pass.nix if it passes wl-copy --sensitive"
    (prev.pass.overrideAttrs (oldAttrs: {
      postPatch = (oldAttrs.postPatch or "") + ''
        substituteInPlace src/password-store.sh \
          --replace-fail 'local copy_cmd=( wl-copy )' \
                         'local copy_cmd=( wl-copy --sensitive )'
      '';
    }));
}
