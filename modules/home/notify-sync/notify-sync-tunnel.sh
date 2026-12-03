# Usage: notify-sync-tunnel <peer> <local socket> <peer's bus socket>
# Forwards a peer's session bus over SSH for notify-sync. While the peer is
# unreachable (off or asleep) it waits quietly rather than failing on every
# connect timeout, and a session lost because the peer went away exits cleanly;
# systemd restarts it either way.
peer=$1
socket=$2
peer_bus=$3

reachable() {
  nc -z -w 5 "$peer" 22 2>/dev/null
}

until reachable; do
  sleep 10
done

status=0
ssh -N \
  -o BatchMode=yes \
  -o ConnectTimeout=10 \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=10 \
  -o ServerAliveCountMax=3 \
  -o StreamLocalBindUnlink=yes \
  -L "$socket:$peer_bus" \
  "$peer" || status=$?

# 255 is ssh's own error; with the peer gone it's just the peer going to sleep.
if ((status == 255)) && ! reachable; then
  echo "$peer became unreachable"
  exit 0
fi
exit "$status"
