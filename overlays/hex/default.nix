{ flake, ... }:
_final: prev:
{
  # Hex moves deleted and expired meetings to the Trash with a bare rename, which
  # fails across mounts (EXDEV): with impermanence, ~/.local/share/hex and
  # ~/Documents are bind mounts from /persist, and the Trash is on the root, so
  # meeting deletes and audio expiry failed. The patch copies, then removes.
  # Remove once upstream handles EXDEV; a rewritten move_to_trash_in fails the patch.
  # Replaces nixpkgs' unrelated hex (a hex viewer), as Hex's own overlay does.
  hex = flake.inputs.hex.packages.${prev.stdenv.hostPlatform.system}.hex.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./trash-across-mounts.patch ];
  });
}
