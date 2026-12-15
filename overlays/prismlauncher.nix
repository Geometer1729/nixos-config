_:
final: prev: {
  # HACK: PrismLauncher's runtime library path lacks libraries needed by mods.
  # Remove when: nixpkgs' PrismLauncher includes libvlc and nss in runtimeLibs.
  prismlauncher = prev.prismlauncher.override {
    additionalLibs = [
      final.libvlc # Required for watermedia mod
      final.nss # Required for some mods
    ];
  };
}
