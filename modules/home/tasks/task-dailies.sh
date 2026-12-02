# Usage: task-dailies
# Adds today's routine tasks from the wiki's recur.md. Bullets under "## Daily"
# are added every day and expire at midnight; bullets under a weekday heading
# ("## Monday") are added on that day and expire a week later.
# Each bullet has strftime codes expanded and is passed to `task add`, so it
# may carry attributes. The raw bullet is kept in the `routine` UDA to
# identify it across days.

source "$SCRIPTS_LIB/task-notes.sh"

RECUR="$TASK_NOTES_DIR/recur.md"

task sync || echo "Sync failed, continuing with local replica" >&2

mapfile -t EXISTING < <(task routine.any: entry.after:today export | jq -r '.[].routine')
mapfile -t ROUTINES < <(awk -v day="$(date +%A)" '
  /^## / { kind = $0 ~ "^## Daily[[:space:]]*$" ? "daily" : $0 ~ "^## " day "[[:space:]]*$" ? "weekly" : "" }
  kind && sub(/^- +/, "") { print kind "\t" $0 }
' "$RECUR")

for ROUTINE in "${ROUTINES[@]}"; do
  KIND=${ROUTINE%%$'\t'*} LINE=${ROUTINE#*$'\t'}
  for SEEN in "${EXISTING[@]}"; do
    [ "$SEEN" = "$LINE" ] && continue 2
  done
  case $KIND in
    daily) UNTIL=tomorrow ;;
    weekly) UNTIL=today+1wk ;;
  esac
  read -ra ARGS <<<"$(date +"$LINE")"
  task add "${ARGS[@]}" "+$KIND" +next due:eod until:"$UNTIL" routine:"$LINE"
done

task sync || echo "Sync failed" >&2
