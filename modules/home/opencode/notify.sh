# Replace the aggregate OpenCode notification, discovering its ID from Mako.
# Only this short delivery operation needs a lock; session state stays in OpenCode.
exec 9>"$XDG_RUNTIME_DIR/opencode-notify.lock"
flock 9

# Click metadata belongs to the delivered popup, not a newly computed waiting list.
target_file="$XDG_RUNTIME_DIR/opencode-notify.target"
if [[ "${1-}" == "--focus" ]]; then
  target=$(jq -e --argjson id "${2?Expected a notification ID}" 'select(.id == $id)' "$target_file")
  flock -u 9
  # An agent blocked in a browse handoff needs the browser tab, not its terminal.
  # Hyprland's focus_on_activate follows the window browse raises.
  # HACK: `browse show` fails when the handoff already ended; that falls through
  # to focusing the terminal.
  # Upstream: anomalyco/browse#254
  # Remove when: the deployed browse has the #254 fix (closed) and `browse show`
  # raises a tab whose handoff ended.
  tab=$(jq -r '.tab // ""' <<<"$target")
  browse=$(jq -r '.browse // ""' <<<"$target")
  if [[ -n "$tab" && -n "$browse" ]] \
    && OPENCODE_BROWSER_AUTOSTART=false timeout 10 "$browse" show "$tab" >/dev/null; then
    exit 0
  fi
  jq -c '.sessionID' <<<"$target" | socat -T 2 - "UNIX-CONNECT:$(jq -r '.socket' <<<"$target")"
  exit 0
fi

summary="${1?Expected a notification summary (empty to clear)}"
body="${2-}"
key="${3-}"
session="${4-}"
socket="${5-}"
tab="${6-}"
browse="${7-}"
# Delivery receipt only: the waiting list is still rebuilt from OpenCode. Keeping
# this in /run makes dismissal survive refreshes/reloads, but not a new login.
receipt="$XDG_RUNTIME_DIR/opencode-notify.last"
fingerprint=$(printf '%s\0%s\0%s' "$summary" "$body" "$key" | sha256sum)
current=$(makoctl list -j | jq '[.[] | select(.app_name == "OpenCode" and .category == "opencode.waiting")]')

if [[ -z "$summary" ]]; then
  while read -r id; do
    makoctl dismiss --no-history -n "$id"
  done < <(jq -r '.[].id' <<<"$current")
  rm -f "$target_file"
  printf '%s\n' "$fingerprint" >"$receipt"
  exit 0
fi

# Recover cleanly even if an older process left duplicate aggregate notifications.
while read -r id; do
  makoctl dismiss --no-history -n "$id"
done < <(jq -r '.[1:][].id' <<<"$current")

# A missing popup with an unchanged receipt was dismissed. Repeated events,
# reconnects, and unrelated sessions must not resurrect it.
id=$(jq -r '.[0].id // 0' <<<"$current")
if [[ ! -f "$receipt" || "$(<"$receipt")" != "$fingerprint" ]]; then
  id=$(notify-send --print-id --app-name=OpenCode --category=opencode.waiting \
    --urgency=normal --expire-time=0 --replace-id="$id" -- "$summary" "$body")
  printf '%s\n' "$fingerprint" >"$receipt"
fi

# Refresh the socket address after service restarts even if the popup is unchanged.
jq -n --argjson id "$id" --arg sessionID "$session" --arg socket "$socket" --arg tab "$tab" --arg browse "$browse" \
  '{id: $id, sessionID: $sessionID, socket: $socket, tab: $tab, browse: $browse}' >"$target_file"
