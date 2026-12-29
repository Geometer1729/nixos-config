# Usage: task-import
# Imports Linear issues, GitHub PRs and Slack To-dos with bugwarrior, then makes each issue
# depend on its open sub-issues and each PR on its issues, so the work shows once,
# and marks an issue +waiting while only sub-issues assigned to other people are left.
# Runs on workstations (durin, gimli) and serializes across hosts via an exclusive
# flock on narvi so two machines never import concurrently and duplicate tasks.
# Exits non-zero if any bugwarrior target failed, after finishing the rest.

# Serialize the sync -> import -> sync critical section across workstations using
# an exclusive flock on narvi. Released automatically when the SSH process exits.
# Beside the lock, narvi keeps the name of a host whose imported tasks may not
# be on the sync server yet: set before the import, cleared once a sync
# succeeds. Lines sent to the coprocess set (UNSYNCED host) or clear (SYNCED) it.
coproc lock_ssh {
  # shellcheck disable=SC2016 # expanded on narvi
  ssh -T -o BatchMode=yes -o ConnectTimeout=10 narvi '
    mkdir -p "$HOME/.cache" && exec 9>"$HOME/.cache/task-import.lock" || exit
    flock -n 9 || { echo BUSY; exit; }
    unsynced=$HOME/.cache/task-import.unsynced
    echo "LOCKED $(cat "$unsynced" 2>/dev/null)"
    while read -r command host; do
      case $command in
        UNSYNCED) echo "$host" >"$unsynced" ;;
        SYNCED) rm -f "$unsynced" ;;
      esac
    done'
}
lock_out=${lock_ssh[0]}
lock_in=${lock_ssh[1]}
config=""
# shellcheck disable=SC2329 # invoked by EXIT trap below
cleanup() {
  [ -n "$config" ] && rm -f "$config"
  exec {lock_in}>&- 2>/dev/null || true
  exec {lock_out}<&- 2>/dev/null || true
  if [ -n "${lock_ssh_PID:-}" ]; then
    wait "$lock_ssh_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

lock_state="" unsynced=""
read -r -t 15 lock_state unsynced <&"$lock_out" || true
case "$lock_state" in
  LOCKED) ;;
  BUSY)
    echo "Another host is currently running task-import; skipping." >&2
    exit 0
    ;;
  *)
    echo "Could not acquire task-import lock on narvi; aborting to avoid duplicate tasks." >&2
    exit 1
    ;;
esac

linear() {
  curl -sSf https://api.linear.app/graphql \
    -H "Authorization: $(</run/secrets/linear_api_key)" \
    -H 'Content-Type: application/json' \
    --data "$(jq -n --arg query "$1" '{$query}')"
}

slack() {
  curl -sSf "https://slack.com/api/$1" \
    -H "Authorization: Bearer $(</run/secrets/slack_session_token)" \
    -H "Cookie: d=$(</run/secrets/slack_session_cookie)" \
    "${@:2}" | jq -ec 'if .ok then . else error("Slack \(.error)") end'
}

host=$(uname -n)
if [[ -n $unsynced && $unsynced != "$host" ]]; then
  echo "$unsynced imported tasks that may not have reached the sync server; importing here could duplicate them." >&2
  echo "Run task-import (or task sync) on $unsynced, or clear ~/.cache/task-import.unsynced on narvi if its tasks are synced." >&2
  exit 1
fi

# Fail fast if pre-sync fails: importing without the latest synced replica could
# duplicate tasks already created on another workstation.
task sync
# This host's earlier import, if unsynced, is on the server now.
[[ -z $unsynced ]] || echo SYNCED >&"$lock_in"

status=0

# Check a Slack to-do off once its task is done or deleted. Otherwise the pull
# would reopen a completed task, or re-create a deleted one.
open_slack_todos() {
  local cursor="" page
  while :; do
    page=$(slack saved.list -d filter=todo -d limit=50 --data-urlencode "cursor=$cursor") || return
    jq -r '.saved_items[] | "\(.item_id):\(.ts)"' <<<"$page"
    cursor=$(jq -r '.response_metadata.next_cursor // ""' <<<"$page")
    [ -n "$cursor" ] || return 0
  done
}
slack_ids=$(task rc.context= '( status:completed or status:deleted )' slackid.any: export | jq -r '.[].slackid')
if [ -n "$slack_ids" ]; then
  if open_todos=$(open_slack_todos); then
    comm -12 <(sort -u <<<"$open_todos") <(sort -u <<<"$slack_ids") | (
      failed=0
      while IFS=: read -r channel ts; do
        echo "Checking off Slack to-do $channel:$ts" >&2
        slack saved.update -d item_type=message -d "item_id=$channel" -d "ts=$ts" -d mark=completed >/dev/null || failed=1
      done
      exit "$failed"
    ) || status=1
  else
    status=1
  fi
fi

# The config is in a public repo, so look the assignee's email up instead.
email=$(linear '{ viewer { email } }' | jq -er .data.viewer.email)
config=$(mktemp --suffix=.toml)
template=$(<"$BUGWARRIOR_CONFIG")
printf '%s\n' "${template//@LINEAR_EMAIL@/"$email"}" >"$config"

# HACK: bugwarrior leaves its PID lockfile behind when a pull is killed
# mid-run (a deploy, a reboot), and the data directory is persisted, so every
# later pull would fail with "taskrc repository is currently locked". Clear the
# lock unless its PID is a running bugwarrior.
# Remove when: bugwarrior's pull ignores a lockfile whose PID is not a running bugwarrior.
#
# After a reboot the PID may belong to something else, so check the command
# line, not just that the PID exists.
lock="$(task _get rc.data.location)/bugwarrior.lockfile"
if [ -e "$lock" ]; then
  pid=$(cat "$lock" 2>/dev/null) || pid=""
  if [[ "$pid" =~ ^[0-9]+$ ]] && [[ "$(tr '\0' ' ' 2>/dev/null <"/proc/$pid/cmdline")" == *bugwarrior* ]]; then
    echo "bugwarrior is still running as PID $pid, leaving its lock" >&2
  else
    echo "Removing stale bugwarrior lock (PID '$pid' is not bugwarrior)" >&2
    rm -f "$lock"
  fi
fi

# Until the final sync succeeds, a run cut short anywhere after this point
# (failure, kill, reboot) leaves tasks only this host has.
echo "UNSYNCED $host" >&"$lock_in"
output=$(BUGWARRIORRC="$config" bugwarrior pull 2>&1) || status=$?
printf '%s\n' "$output" >&2
# HACK: a failed bugwarrior target only logs "Aborted [target]"; bugwarrior
# pull still exits 0, so scan its output.
# Remove when: bugwarrior pull exits non-zero when a target aborts.
if grep -q '^ERROR:.*Aborted \[' <<<"$output"; then
  status=1
fi

# An issue depends on the tasks of its open sub-issues; the import only brings
# in sub-issues assigned to me. While every open sub-issue is assigned to
# someone else, the issue is +waiting instead of +next; an unassigned one may
# still be mine, so it keeps the issue +next. importwaiting marks the +waiting
# the import added, the only kind it takes away again.
# A PR is part of its issues' work (Linear attaches PRs from the branch name or
# magic words, and one issue often takes several), so its task depends on
# theirs and stays hidden behind them. Once they close, a PR still open shows
# again, asking to be merged or closed.
issues=$(linear '{ viewer { assignedIssues(filter: {state: {type: {in: ["unstarted", "started"]}}}) { nodes {
  identifier attachments { nodes { url } }
  children(filter: {state: {type: {nin: ["completed", "canceled", "duplicate"]}}}) { nodes { identifier assignee { isMe } } }
} } } }')
while read -r -a modification; do
  task rc.confirmation=off "${modification[0]}" modify "${modification[@]:1}" || status=1
done < <(task status:pending '( linearidentifier.any: or githuburl.any: )' export |
  jq -r --argjson issues "$issues" '
    (map(select(.githuburl) | {key: .githuburl, value: .uuid}) | from_entries) as $prs
    | (map(select(.linearidentifier) | {key: .linearidentifier, value: .uuid}) | from_entries) as $subs
    | ($issues.data.viewer.assignedIssues.nodes | map({key: .identifier, value: .}) | from_entries) as $linear
    | (map({key: .uuid, value: (.depends // [])}) | from_entries) as $depends
    | .[] | select(.linearidentifier) as $task
    | $linear[$task.linearidentifier] // empty
    | .children.nodes as $open
    | (any($task.tags[]?; . == "waiting")) as $tagged
    | (($open | length > 0) and all($open[]; .assignee != null and .assignee.isMe == false)) as $waiting
    | [.attachments.nodes[].url | $prs[.] // empty] as $attached
    | (
        [$open[].identifier | $subs[.] // empty | select(IN($depends[$task.uuid][]) | not) | "depends:\(.)"]
        + if $waiting and ($tagged or $task.importwaiting | not) then ["+waiting", "-next", "importwaiting:now"]
          elif ($waiting | not) and $task.importwaiting and $tagged then ["-waiting", "+next", "importwaiting:"]
          elif ($waiting | not) and $task.importwaiting then ["importwaiting:"]
          else [] end
        | select(length > 0)
        | "\($task.uuid) \(join(" "))"
      ), (
        $attached[] | select(IN($depends[.][]; $task.uuid) | not) | "\(.) depends:\($task.uuid)"
      )')

if task sync; then
  echo SYNCED >&"$lock_in"
else
  echo "Final sync failed; other hosts won't import until this host syncs." >&2
  status=1
fi
exit "$status"
