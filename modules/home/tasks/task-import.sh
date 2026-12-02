# Usage: task-import
# Imports Linear issues and GitHub PRs with bugwarrior, then makes each issue
# depend on its open PRs and sub-issues so the work shows once, and marks it
# +waiting while only other people's sub-issues are left. Run it on one host only
# (tasks.import.enable): two replicas importing before they sync would
# duplicate tasks.
# Exits non-zero if any bugwarrior target failed, after finishing the rest.

linear() {
  curl -sSf https://api.linear.app/graphql \
    -H "Authorization: $(</run/secrets/linear_api_key)" \
    -H 'Content-Type: application/json' \
    --data "$(jq -n --arg query "$1" '{$query}')"
}

task sync || echo "Sync failed, continuing with local replica" >&2

# The config is in a public repo, so look the assignee's email up instead.
email=$(linear '{ viewer { email } }' | jq -er .data.viewer.email)
config=$(mktemp --suffix=.toml)
trap 'rm -f "$config"' EXIT
template=$(<"$BUGWARRIOR_CONFIG")
printf '%s\n' "${template//@LINEAR_EMAIL@/"$email"}" >"$config"

status=0
output=$(BUGWARRIORRC="$config" bugwarrior pull 2>&1) || status=$?
printf '%s\n' "$output" >&2
# A failed target only logs "Aborted [target]"; bugwarrior still exits 0.
if grep -q '^ERROR:.*Aborted \[' <<<"$output"; then
  status=1
fi

# An issue depends on the tasks of its attached PRs (Linear attaches them from
# the branch name or magic words) and of its open sub-issues; the import only
# brings in sub-issues assigned to me. While every open sub-issue is someone
# else's, the issue is +waiting instead of +next. importwaiting marks the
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
    | (($open | length > 0) and all($open[]; .assignee.isMe != true)) as $waiting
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
