# shellcheck shell=bash
set -euo pipefail

usage() {
  echo "Usage: deploy (switch|boot|test|build) [HOST...]" >&2
  echo "Deploys \$NH_FLAKE to each HOST (default: the fleet, $FLEET_HOSTS)." >&2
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
[ "${#hosts[@]}" -gt 0 ] || read -ra hosts <<<"$FLEET_HOSTS"

flags=(--elevation-strategy passwordless)
# HACK: nh runs `switch-to-configuration switch` before it sets the system
# profile and bootloader, so a failed unit (exit 4) would leave the old
# generation selected for the next boot. This flag makes nh warn and still set them.
# Remove when: nh sets the system profile and bootloader before activating, as
# nixos-rebuild does, so a failed unit no longer skips them.
[ "$action" = switch ] && flags+=(--continue-on-activation-failure)

for host in "${hosts[@]}"; do
  nh os "$action" "${NH_FLAKE:-$HOME/conf}" -H "$host" --target-host "$host" "${flags[@]}"
done
