# List every hack (workaround) marked in a repository, with its removal
# condition and the state of its upstream issue or PR. A hack is marked by one
# comment block (#, //, -- or <!-- -->) whose first line starts with "HACK:":
#   # HACK: <what it works around and why>.
#   # Upstream: owner/repo#N (or a GitHub issue/PR URL)
#   # Remove when: <checkable condition>.
usage() {
  echo "Usage: hacks [--json] [--no-fetch] [--check] [repo-path]"
  echo "Lists the HACK: markers in the repository's tracked files."
  echo "  --json      print a JSON array instead of text"
  echo "  --no-fetch  don't look up upstream issue and PR states with gh"
  echo "  --check     only validate the markers; exit 1 if one lacks 'Remove when:'"
}
json=0 fetch=1 check=0 repo=.
while (($#)); do
  case "$1" in
    -h | --help) usage; exit 0 ;;
    --json) json=1 ;;
    --no-fetch) fetch=0 ;;
    --check) check=1 fetch=0 ;;
    -*) usage >&2; exit 2 ;;
    *) repo=$1 ;;
  esac
  shift
done
repo=$(git -C "$repo" rev-parse --show-toplevel)

# git grep exits 1 when nothing matches.
{ git -C "$repo" grep -nIE '^[[:space:]]*(#|//|--|<!--)[[:space:]]*HACK:' -- ':!update-reports' || (($? == 1)); } |
  JSON=$json FETCH=$fetch CHECK=$check REPO=$repo python3 -I "$SCRIPTS_LIB/hacks.py"
