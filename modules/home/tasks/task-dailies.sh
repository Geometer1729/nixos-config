# Usage: task-dailies
# Adds today's routine tasks from the wiki's recur.md. Each "## " heading is a
# systemd OnCalendar rule ("Daily", "Mon", "*-*-01"): its bullets are added on
# the days the rule elapses, tagged +routine, and expire when it next elapses
# after today.
# Each bullet has strftime codes expanded and is passed to `task add`, so it
# may carry attributes. The raw bullet is kept in the `routine` UDA to
# identify it across days.

source "$SCRIPTS_LIB/task-notes.sh"

RECUR="$TASK_NOTES_DIR/recur.md"
TODAY=$(date +%F)
BASE="$(date -d yesterday +%F) 23:59:59"

task sync || echo "Sync failed, continuing with local replica" >&2

# Prints the dates on which RULE elapses after yesterday, one per line.
elapses() {
  systemd-analyze calendar --base-time="$BASE" --iterations=3 "$1" |
    awk '/^ *(Next elapse|Iteration #[0-9]+):/ { print $4 }'
}

mapfile -t EXISTING < <(task routine.any: entry.after:today export | jq -r '.[].routine')
mapfile -t ROUTINES < <(awk '
  /^## / { rule = $0; sub(/^## +/, "", rule); sub(/[[:space:]]+$/, "", rule); next }
  rule != "" && sub(/^- +/, "") { print rule "\t" $0 }
' "$RECUR")

declare -A EXPIRES
for ROUTINE in "${ROUTINES[@]}"; do
  RULE=${ROUTINE%%$'\t'*} LINE=${ROUTINE#*$'\t'}
  if [ -z "${EXPIRES[$RULE]+set}" ]; then
    if ! DATES=$(elapses "$RULE"); then
      echo "Skipping \"## $RULE\": not a systemd calendar rule" >&2
      EXPIRES[$RULE]=
      continue
    fi
    mapfile -t DATES <<<"$DATES"
    EXPIRES[$RULE]=
    if [ "${DATES[0]}" = "$TODAY" ]; then
      # A rule elapsing more often than the iterations reach expires tomorrow.
      EXPIRES[$RULE]=$(date -d tomorrow +%F)
      for DATE in "${DATES[@]:1}"; do
        if [[ $DATE > $TODAY ]]; then
          EXPIRES[$RULE]=$DATE
          break
        fi
      done
    fi
  fi
  [ -n "${EXPIRES[$RULE]}" ] || continue
  for SEEN in "${EXISTING[@]}"; do
    [ "$SEEN" = "$LINE" ] && continue 2
  done
  read -ra ARGS <<<"$(date +"$LINE")"
  task add "${ARGS[@]}" +routine +next due:eod until:"${EXPIRES[$RULE]}" routine:"$LINE"
done

task sync || echo "Sync failed" >&2
