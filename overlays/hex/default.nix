{ flake, ... }:
_final: prev:
{
  # HACK: nixpkgs' hex is a hex viewer, so use the meeting recorder's own package.
  # Remove when: nixpkgs packages anomalyco/hex with Linux recording and MCP support.
  hex = flake.inputs.hex.packages.${prev.stdenv.hostPlatform.system}.hex;
}
