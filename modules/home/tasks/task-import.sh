# Usage: task-import
# Imports Linear issues, GitHub PRs and Slack To-dos with bugwarrior, then makes each issue
# depend on its open PRs and sub-issues so the work shows once, and marks it
# +waiting while only sub-issues assigned to other people are left. Run it on one host only
# (tasks.import.enable): two replicas importing before they sync would
# duplicate tasks.
# Exits non-zero if any bugwarrior target failed, after finishing the rest.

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

task sync || echo "Sync failed, continuing with local replica" >&2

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
trap 'rm -f "$config"' EXIT
template=$(<"$BUGWARRIOR_CONFIG")
printf '%s\n' "${template//@LINEAR_EMAIL@/"$email"}" >"$config"

output=$(BUGWARRIORRC="$config" bugwarrior pull 2>&1) || status=$?
printf '%s\n' "$output" >&2
# A failed target only logs "Aborted [target]"; bugwarrior still exits 0.
if grep -q '^ERROR:.*Aborted \[' <<<"$output"; then
  status=1
fi

# An issue depends on the tasks of its attached PRs (Linear attaches them from
# the branch name or magic words) and of its open sub-issues; the import only
# brings in sub-issues assigned to me. While every open sub-issue is assigned
# to someone else, the issue is +waiting instead of +next; an unassigned one
# may still be mine, so it keeps the issue +next. importwaiting marks the
# +waiting the import added, the only kind it takes away again.
issues=$(linear '{ viewer { assignedIssues(filter: {state: {type: {in: ["unstarted", "started"]}}}) { nodes {
  identifier attachments { nodes { url } }
  children(filter: {state: {type: {nin: ["completed", "canceled", "duplicate"]}}}) { nodes { identifier assignee { isMe } } }
} } } }')
task status:pending '( linearidentifier.any: or githuburl.any: )' export |
  jq -r --argjson issues "$issues" '
    (map(select(.githuburl) | {key: .githuburl, value: .uuid}) | from_entries) as $prs
    | (map(select(.linearidentifier) | {key: .linearidentifier, value: .uuid}) | from_entries) as $subs
    | ($issues.data.viewer.assignedIssues.nodes | map({key: .identifier, value: .}) | from_entries) as $linear
    | .[] | select(.linearidentifier) as $task
    | $linear[$task.linearidentifier] // empty
    | .children.nodes as $open
    | (any($task.tags[]?; . == "waiting")) as $tagged
    | (($open | length > 0) and all($open[]; .assignee != null and .assignee.isMe == false)) as $waiting
    | [.attachments.nodes[].url | $prs[.] // empty]
      + [$open[].identifier | $subs[.] // empty]
      | map(select(IN($task.depends // [] | .[]) | not) | "depends:\(.)")
      + if $waiting and ($tagged or $task.importwaiting | not) then ["+waiting", "-next", "importwaiting:now"]
        elif ($waiting | not) and $task.importwaiting and $tagged then ["-waiting", "+next", "importwaiting:"]
        elif ($waiting | not) and $task.importwaiting then ["importwaiting:"]
        else [] end
    | select(length > 0)
    | "\($task.uuid) \(join(" "))"' |
  while read -r -a modification; do
    task rc.confirmation=off "${modification[0]}" modify "${modification[@]:1}"
  done

task sync || echo "Sync failed" >&2
exit "$status"
