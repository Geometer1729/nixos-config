# Usage: opencode-remote HOST [OPENCODE ARGS...]
# An OpenCode TUI on this machine for HOST's background server: sessions, files
# and tools are on HOST, while the TUI's plugins act here, so dictation reaches
# its prompt and pastes read this machine's clipboard. Over ssh both act on HOST.
# A directory argument is a path on HOST.
host=${1:?usage: opencode-remote HOST [OPENCODE ARGS...]}
shift

# Every machine's server listens on all interfaces, and the firewall leaves only
# Tailscale open (serve.sh). Its port and password are in its service.json.
if ! service=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "$host" 'cat ~/.local/state/opencode/service.json'); then
  echo "opencode-remote: could not read the OpenCode server's service.json on $host" >&2
  exit 1
fi
port=$(jq -r '.url | capture(":(?<port>[0-9]+)/?$").port' <<<"$service")
OPENCODE_PASSWORD=$(jq -r '.password' <<<"$service")
export OPENCODE_PASSWORD

# Not exec: tmux-resurrect saves this script's command line, which restores the
# connection (see @restore-processes); OpenCode's own would restore a local TUI.
opencode --server "http://$host:$port" "$@"
