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

for host in "${hosts[@]}"; do
  nh os "$action" "${NH_FLAKE:-$HOME/conf}" -H "$host" --target-host "bbrian@$host" "${flags[@]}"
done
