flake := justfile_directory()

# Show available commands
default:
  @just --list

# Update system configuration and commit changes
update:
  flake-repin "{{flake}}"
  nh os switch -u "{{flake}}" && nix develop --command "git add . && git commit -m update"
  nix develop "{{flake}}" --command health --local

# Test configuration without switching
test:
  nh os test "{{flake}}"
  nix flake check "{{flake}}"
  nix develop "{{flake}}" --command health --local

# Switch to this checkout in its own unit, safe from OpenCode/sshd restarts
switch:
  #!/usr/bin/env bash
  set -euo pipefail
  # HACK: this recipe re-implements `nh os switch` (build, set the system profile, then
  # activate in a transient unit). nh 4.5 activates in a transient unit too, but sets
  # the profile and bootloader afterwards from its own process: a switch that restarts
  # OpenCode or sshd kills that process, so the new generation never becomes the boot
  # default.
  # Remove when: nh sets the system profile and bootloader before activating (as
  # deploy.sh's marker also waits for); then make this `nh os switch` and drop
  # AGENTS.md's "Don't run nh os switch" rule.
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  nh os build "{{flake}}" --out-link "$tmp/system"
  system=$(readlink -f "$tmp/system")
  sudo nix-env -p /nix/var/nix/profiles/system --set "$system"
  unit="switch-$(date +%s)"
  status=0
  sudo systemd-run --collect --wait --quiet --unit="$unit" "$system/bin/switch-to-configuration" switch || status=$?
  journalctl -u "$unit" -o cat --no-pager | grep -v '^sops-install-secrets: Imported'
  exit "$status"

# Move npm, GitLab-release and Docker pins in flake.nix to what they follow (like npm update)
repin:
  flake-repin "{{flake}}"

# Build configuration
build:
  nh os build "{{flake}}"

# Format Nix files
fmt:
  nixpkgs-fmt "{{flake}}"

# Clean old generations (keep 3)
clean:
  for host in $(nix eval --raw --file "{{flake}}/fleet.nix" --apply 'f: toString (builtins.attrNames f)'); do ssh "$host" nh clean all --keep 3 --optimise; done

# Garbage collect Nix store
gc:
  nix-collect-garbage -d

# Clear failed systemd states to stop repeated notifications
clear-notos:
  systemctl --user reset-failed
  systemctl reset-failed

# edit a sops secrets file (common, workstations, durin, gimli, narvi)
secrets file="workstations":
  SOPS_AGE_KEY="$(pass show nixos/sops-age/admin)" sops edit "./modules/nixos/secrets/{{file}}.yaml"

# Deploy this checkout (default: switch on every host)
deploy action="switch" *hosts:
  NH_FLAKE="{{flake}}" deploy {{action}} {{hosts}}
