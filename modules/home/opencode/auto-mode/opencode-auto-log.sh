# Summarises the auto-mode plugin's decisions: per day, how many permission
# checks there were and how many came to you; then what asked most often.
#   opencode-auto-log [DAYS]    summary of the last DAYS days (default 7)
#   opencode-auto-log --asks [N]  the last N prompts (default 20), with reasons
#   opencode-auto-log --raw     the log's path
log="$AUTO_MODE_LOG"

if [[ "${1:-}" == "--raw" ]]; then
  echo "$log"
  exit 0
fi
if [[ ! -s "$log" ]]; then
  echo "No auto-mode decisions logged yet ($log)." >&2
  exit 0
fi

if [[ "${1:-}" == "--asks" ]]; then
  jq -r 'select(.effect == "ask") |
    "\(.time[0:19])  \(.by)  \(.action): \((.resources // []) | join(" ; ") | .[0:160])\n    \(.reason // "(no reason)")"' "$log" |
    tail -n "$((2 * ${2:-20}))"
  exit 0
fi

days="${1:-7}"
since="$(date -u -d "$days days ago" +%Y-%m-%dT%H:%M:%S)"
jq -rs --arg since "$since" '
  map(select(.effect != null and .time >= $since)) as $all |
  def rate($rows): ($rows | map(select(.effect == "allow")) | length) as $allowed |
    ($rows | map(select(.effect == "ask")) | length) as $asked |
    "\($allowed + $asked) checks, \($asked) prompts, \(if $allowed + $asked == 0 then "-" else (10000 * $allowed / ($allowed + $asked) | floor) / 100 | tostring + "%" end) approved";
  "Per day (UTC):",
  ($all | group_by(.time[0:10])[] | "  \(.[0].time[0:10])  \(rate(.))"),
  "",
  "Prompts by cause:",
  ($all | map(select(.effect == "ask")) | group_by(.by)
    | sort_by(-length)[] | "  \(length)\t\(.[0].by)"),
  "",
  "Most frequent prompt reasons:",
  ($all | map(select(.effect == "ask")) | group_by(.reason // "(none)")
    | sort_by(-length)[:10][] | "  \(length)\t\(.[0].reason // "(none)")"),
  "",
  "Classifier: \($all | map(select(.by == "classifier")) | length) calls, median \($all | map(select(.by == "classifier") | .ms) | sort | if length == 0 then "-" else .[length / 2 | floor] | tostring + " ms" end)"
' "$log"
