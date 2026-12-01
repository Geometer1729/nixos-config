# Paired apps reach the server over Tailscale; the firewall keeps other interfaces closed.
if [ "$(opencode service get | jq -r '.hostname // ""')" != 0.0.0.0 ]; then
  opencode service set hostname 0.0.0.0
fi

# A switch that updates OpenCode would leave the running server on the old build,
# with plugins built for the new one, so stop it and start this build below. That
# interrupts running agents. TUIs keep their build until their terminal restarts them.
# Builds before 2026-12 installed the binary as opencode2; match those too.
current="$(dirname "$(command -v opencode)")/.opencode-wrapped"
version() {
  local path=${1#/nix/store/*-opencode*-}
  printf '%s\n' "${path%%/*}"
}
installed=$(version "$current")
for proc in /proc/[0-9]*; do
  exe=$(readlink "$proc/exe" 2>/dev/null) || continue
  [[ "$exe" == /nix/store/*-opencode*/bin/.opencode*-wrapped && "$exe" != "$current" ]] || continue
  if tr '\0' ' ' <"$proc/cmdline" 2>/dev/null | grep -q ' serve --service'; then
    pid=${proc#/proc/}
    echo "Restarting the OpenCode server: $(version "$exe") -> $installed (PID $pid)" >&2
    kill -TERM "$pid" 2>/dev/null || true
    for _ in {1..100}; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; fi
  fi
done

# A login shell gives agent tools the same environment as a terminal-started server,
# and a separate scope keeps the server alive when this unit is stopped or restarted.
# shellcheck disable=SC2016
exec systemd-run --user --scope --collect --quiet --description="OpenCode server" \
  zsh -lc 'exec "$0" service start' "$(command -v opencode)"
