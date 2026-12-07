{ flake, ... }:
_final: prev:
{
  # Replaces nixpkgs' unrelated hex (a hex viewer), as Hex's own overlay does.
  # Upstream moves to a per-volume Trash across mounts (EXDEV) since #3448, so
  # deletes under the /persist bind mounts no longer need a patch.
  hex = flake.inputs.hex.packages.${prev.stdenv.hostPlatform.system}.hex;
}
