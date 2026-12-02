# shellcheck shell=bash
set -euo pipefail

usage() {
  echo "Usage: deploy (switch|boot|test|build) [HOST...]" >&2
  echo "Deploys \$NH_FLAKE to each HOST (default: durin narvi gimli)." >&2
  exit 2
}

[ "$#" -ge 1 ] || usage
action=$1
shift
case $action in
  switch | boot | test | build) ;;
  *) usage ;;
esac

hosts=("$@")
[ "${#hosts[@]}" -gt 0 ] || hosts=(durin narvi gimli)

flags=(--elevation-strategy passwordless)
# nh runs `switch-to-configuration switch` before it sets the system profile
# and bootloader, so a failed unit (exit 4) would leave the old generation
# selected for the next boot. This flag makes nh warn and still set them.
[ "$action" = switch ] && flags+=(--continue-on-activation-failure)
# nh >= 4.5 wraps remote activation in systemd-run; on systemd < 261 (26.05)
# that is `--pipe`, which dies with the SSH session when activation restarts
# tailscaled. Drop this once every host has systemd >= 261 (NixOS 26.11).
[ "$action" != build ] && flags+=(--no-systemd-run)

for host in "${hosts[@]}"; do
  nh os "$action" "${NH_FLAKE:-$HOME/conf}" -H "$host" --target-host "bbrian@$host" "${flags[@]}"
done
