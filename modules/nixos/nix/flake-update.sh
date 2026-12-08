# Main flake update orchestrator
# Usage: flake-update [--dry-run] [--no-fetch] [--output-dir dir] [flake-path]
#
# Options:
#   --dry-run   Don't actually run nix flake update, just analyze current lock
#   --no-fetch  Skip fetching commits from GitHub/GitLab (faster, less detail)
#   --output-dir  Write artifacts to a run-specific directory
#
# Output:
#   - Backs up old flake.lock to the output directory
#   - Generates changelog in the output directory
#   - Prints summary to stdout

source "$SCRIPTS_LIB/flake-update-lib.sh"

# Parse arguments
DRY_RUN=false
NO_FETCH=false
FLAKE_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --no-fetch)
      NO_FETCH=true
      shift
      ;;
    --output-dir)
      if [[ $# -lt 2 ]]; then
        log_error "--output-dir requires a directory"
        exit 2
      fi
      if [[ -z $2 ]]; then
        log_error "--output-dir requires a directory"
        exit 2
      fi
      FLAKE_UPDATE_DIR=$2
      shift 2
      ;;
    -h|--help)
      echo "Usage: flake-update [--dry-run] [--no-fetch] [--output-dir dir] [flake-path]"
      echo ""
      echo "Options:"
      echo "  --dry-run   Don't run nix flake update, analyze current lock vs git HEAD~1"
      echo "  --no-fetch  Skip fetching commits from GitHub/GitLab"
      echo "  --output-dir DIR  Write artifacts to DIR"
      echo ""
      echo "Output files written to: $FLAKE_UPDATE_DIR/"
      exit 0
      ;;
    *)
      FLAKE_PATH="$1"
      shift
      ;;
  esac
done

export FLAKE_UPDATE_DIR

# Default to current directory
if [[ -z "$FLAKE_PATH" ]]; then
  FLAKE_PATH="."
fi

# Resolve to absolute path
FLAKE_PATH=$(cd "$FLAKE_PATH" && pwd)

# Check for flake.nix
if [[ ! -f "$FLAKE_PATH/flake.nix" ]]; then
  log_error "No flake.nix found in $FLAKE_PATH"
  exit 1
fi

# Check for flake.lock
if [[ ! -f "$FLAKE_PATH/flake.lock" ]]; then
  log_error "No flake.lock found in $FLAKE_PATH"
  exit 1
fi

# Setup output directory
ensure_output_dir

log_info "Flake update for: $FLAKE_PATH"

# Backup current lock file
OLD_LOCK="$FLAKE_UPDATE_DIR/old-flake.lock"
cp "$FLAKE_PATH/flake.lock" "$OLD_LOCK"
log_info "Backed up current flake.lock to $OLD_LOCK"

if $DRY_RUN; then
  log_info "Dry run mode - not running nix flake update"

  # In dry run, try to get old lock from git if available
  if git -C "$FLAKE_PATH" rev-parse --git-dir >/dev/null 2>&1; then
    if git -C "$FLAKE_PATH" show HEAD~1:flake.lock >"$OLD_LOCK" 2>/dev/null; then
      log_info "Using flake.lock from previous git commit for comparison"
    else
      log_warn "Could not get previous flake.lock from git, comparing against self"
    fi
  fi
else
  # npm, GitLab-release and Docker pins are exact, which nix flake update can't move.
  log_info "Running flake-repin..."
  if ! flake-repin "$FLAKE_PATH" 2>&1; then
    log_error "flake-repin failed"
    exit 1
  fi

  # Run nix flake update
  log_info "Running nix flake update..."
  if ! nix flake update --flake "$FLAKE_PATH" 2>&1; then
    log_error "nix flake update failed"
    exit 1
  fi
  log_info "Flake update completed"
fi

NEW_LOCK="$FLAKE_PATH/flake.lock"
CHANGELOG="$FLAKE_UPDATE_DIR/changelog.json"

if $NO_FETCH; then
  log_info "Skipping commit fetch (--no-fetch)"

  # Generate minimal changelog without fetching commits
  # Just show what changed
  jq -n \
    --arg timestamp "$(date -Iseconds)" \
    --arg note "Commit details not fetched (--no-fetch mode)" \
    --argjson old "$(cat "$OLD_LOCK")" \
    --argjson new "$(cat "$NEW_LOCK")" \
    '{
      timestamp: $timestamp,
      note: $note,
      updated: [],
      added: [],
      removed: []
    }' > "$CHANGELOG"
else
  # Generate full changelog with commit details
  log_info "Fetching changelog details..."
  flake-changelog "$OLD_LOCK" "$NEW_LOCK" > "$CHANGELOG"
fi

log_info "Changelog written to: $CHANGELOG"

# Print summary
echo ""
echo "=== Flake Update Summary ==="
echo ""

# Count updates
UPDATED_COUNT=$(jq '.updated | length' "$CHANGELOG")
ADDED_COUNT=$(jq '.added | length' "$CHANGELOG")
REMOVED_COUNT=$(jq '.removed | length' "$CHANGELOG")

echo "Updated: $UPDATED_COUNT inputs"
echo "Added: $ADDED_COUNT inputs"
echo "Removed: $REMOVED_COUNT inputs"
echo ""

if [[ "$UPDATED_COUNT" -gt 0 ]]; then
  echo "Updated inputs:"
  jq -r '.updated[] | "  - \(.name): \(.old_rev[:8])...\(.new_rev[:8]) (\(.total_commits // 0) commits)"' "$CHANGELOG"
  echo ""
fi

if [[ "$ADDED_COUNT" -gt 0 ]]; then
  echo "Added inputs:"
  jq -r '.added[] | "  + \(.name)"' "$CHANGELOG"
  echo ""
fi

if [[ "$REMOVED_COUNT" -gt 0 ]]; then
  echo "Removed inputs:"
  jq -r '.removed[] | "  - \(.name)"' "$CHANGELOG"
  echo ""
fi

# Check for potential breaking changes
BREAKING_KEYWORDS="breaking|deprecat|remov|migrat|renam|BREAKING"
BREAKING_COMMITS=$(jq -r ".updated[].commits[]?.message // empty" "$CHANGELOG" | grep -iE "$BREAKING_KEYWORDS" || true)

if [[ -n "$BREAKING_COMMITS" ]]; then
  echo "=== Potential Breaking Changes ==="
  echo "$BREAKING_COMMITS" | head -20
  echo ""
fi

echo "Full changelog: $CHANGELOG"
echo ""

# Inputs whose requested branch changed (a release bump such as nixos-26.05 ->
# nixos-26.11). Their commit lists span two release branches and are capped,
# so they are reviewed through release notes instead.
REF_CHANGES_FILE="$FLAKE_UPDATE_DIR/ref-changes.json"
while IFS= read -r input; do
  old_ref=$(get_input_ref "$OLD_LOCK" "$input")
  new_ref=$(get_input_ref "$NEW_LOCK" "$input")
  if [[ -n "$old_ref$new_ref" && "$old_ref" != "$new_ref" ]]; then
    jq -n --arg name "$input" --arg old_ref "$old_ref" --arg new_ref "$new_ref" \
      '{name: $name, old_ref: $old_ref, new_ref: $new_ref}'
  fi
done < <(get_direct_inputs "$NEW_LOCK") | jq -s '.' > "$REF_CHANGES_FILE"

if [[ $(jq 'length' "$REF_CHANGES_FILE") -gt 0 ]]; then
  echo "=== Branch Changes (release bump) ==="
  jq -r '.[] | "  - \(.name): \(.old_ref) -> \(.new_ref)"' "$REF_CHANGES_FILE"
  echo ""
fi

# Check if the root nixpkgs input was updated and run specialized analysis.
# Some locks contain additional followed nixpkgs nodes; those may be unchanged
# even when the root nixpkgs input changed.
NIXPKGS_OLD_LOCKED=$(get_input_info "$OLD_LOCK" nixpkgs)
NIXPKGS_NEW_LOCKED=$(get_input_info "$NEW_LOCK" nixpkgs)
NIXPKGS_OLD_REV=$(get_rev "$NIXPKGS_OLD_LOCKED")
NIXPKGS_NEW_REV=$(get_rev "$NIXPKGS_NEW_LOCKED")
NIXPKGS_OLD_REF=$(get_input_ref "$OLD_LOCK" nixpkgs)
NIXPKGS_NEW_REF=$(get_input_ref "$NEW_LOCK" nixpkgs)

if [[ -n "$NIXPKGS_NEW_REV" && "$NIXPKGS_OLD_REF" != "$NIXPKGS_NEW_REF" ]] && ! $NO_FETCH; then
  # A release bump: the old revision is on another branch, so there is no
  # commit range to scan. Extract the new release's notes instead.
  log_info "nixpkgs moved $NIXPKGS_OLD_REF -> $NIXPKGS_NEW_REF; extracting release notes..."
  NIXPKGS_REPO="${NIXPKGS_REPO:-$HOME/Code/nixpkgs}"
  RELEASE=$(sed -n 's/.*[^0-9]\([0-9][0-9]\)\.\([0-9][0-9]\)$/\1\2/p' <<<"$NIXPKGS_NEW_REF")
  NOTES_DIR="$FLAKE_UPDATE_DIR/release-notes"
  mkdir -p "$NOTES_DIR"
  if ! git -C "$NIXPKGS_REPO" cat-file -e "$NIXPKGS_NEW_REV^{commit}" 2>/dev/null; then
    git -C "$NIXPKGS_REPO" fetch --no-tags origin "$NIXPKGS_NEW_REV" >&2
  fi
  NOTES=()
  NOTES_ERROR=""
  if [[ -z $RELEASE ]]; then
    NOTES_ERROR="could not read a release number from ref $NIXPKGS_NEW_REF"
  else
    for notes in "nixos/doc/manual/release-notes/rl-$RELEASE.section.md" "doc/release-notes/rl-$RELEASE.section.md"; do
      out="$NOTES_DIR/nixpkgs-${notes%%/*}-rl-$RELEASE.md"
      if git -C "$NIXPKGS_REPO" show "$NIXPKGS_NEW_REV:$notes" >"$out" 2>/dev/null; then
        NOTES+=("$out")
      else
        rm -f "$out"
        NOTES_ERROR="missing $notes at $NIXPKGS_NEW_REV"
      fi
    done
  fi
  jq -n \
    --arg old_rev "$NIXPKGS_OLD_REV" \
    --arg new_rev "$NIXPKGS_NEW_REV" \
    --arg old_ref "$NIXPKGS_OLD_REF" \
    --arg new_ref "$NIXPKGS_NEW_REF" \
    --arg error "$NOTES_ERROR" \
    '{
      old_rev: $old_rev,
      new_rev: $new_rev,
      release_bump: {old_ref: $old_ref, new_ref: $new_ref},
      release_notes: $ARGS.positional,
      range_complete: false,
      relevant_changes: []
    } + (if $error == "" then {} else {error: $error} end)' \
    --args "${NOTES[@]}" > "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json"
  echo "=== nixpkgs Release Bump ==="
  echo "No commit range across release branches; review the release notes:"
  printf '  %s\n' "${NOTES[@]}"
  [[ -n $NOTES_ERROR ]] && log_warn "release notes: $NOTES_ERROR"
  echo ""
elif [[ -n "$NIXPKGS_OLD_REV" && -n "$NIXPKGS_NEW_REV" && "$NIXPKGS_OLD_REV" != "$NIXPKGS_NEW_REV" ]]; then
  if ! $NO_FETCH; then
    log_info "nixpkgs was updated, running specialized analysis..."
    NIXPKGS_ANALYSIS_ERROR="$FLAKE_UPDATE_DIR/nixpkgs-changelog.err"
    if FLAKE_PATH="$FLAKE_PATH" nixpkgs-changelog "$NIXPKGS_OLD_REV" "$NIXPKGS_NEW_REV" --json > "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json" 2>"$NIXPKGS_ANALYSIS_ERROR"; then
      NIXPKGS_MATCHES=$(jq '.relevant_changes | length' "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json")
      echo ""
      echo "=== nixpkgs Changes (filtered by your config) ==="
      echo "Found $NIXPKGS_MATCHES changes affecting your packages"
      if [[ "$NIXPKGS_MATCHES" -gt 0 ]]; then
        jq -r '.relevant_changes[] | "  [\(.package)] \(.message)"' "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json"
      fi
      echo ""
      echo "Full nixpkgs analysis: $FLAKE_UPDATE_DIR/nixpkgs-changelog.json"
      rm -f "$NIXPKGS_ANALYSIS_ERROR"
    else
      log_warn "nixpkgs analysis failed; see $NIXPKGS_ANALYSIS_ERROR"
      jq -n \
        --arg old_rev "$NIXPKGS_OLD_REV" \
        --arg new_rev "$NIXPKGS_NEW_REV" \
        --arg error_file "$NIXPKGS_ANALYSIS_ERROR" \
        '{
          old_rev: $old_rev,
          new_rev: $new_rev,
          error: "nixpkgs-changelog failed",
          error_file: $error_file,
          relevant_changes: []
        }' > "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json"
    fi
  fi
fi

# Output paths for Claude to use
echo ""
echo "=== Output Files ==="
echo "Old lock: $OLD_LOCK"
echo "New lock: $NEW_LOCK"
echo "Changelog: $CHANGELOG"
if [[ -f "$FLAKE_UPDATE_DIR/nixpkgs-changelog.json" ]]; then
  echo "nixpkgs analysis: $FLAKE_UPDATE_DIR/nixpkgs-changelog.json"
fi
if [[ -f "$FLAKE_UPDATE_DIR/all-nixpkgs-commits.txt" ]]; then
  echo "All nixpkgs commits: $FLAKE_UPDATE_DIR/all-nixpkgs-commits.txt"
fi
if [[ -f "$FLAKE_UPDATE_DIR/unmatched-nixpkgs-commits.txt" ]]; then
  echo "Unmatched nixpkgs commits: $FLAKE_UPDATE_DIR/unmatched-nixpkgs-commits.txt"
  echo "Nixpkgs review batches: $FLAKE_UPDATE_DIR/nixpkgs-batches"
fi
if [[ -f "$FLAKE_UPDATE_DIR/config-packages.txt" ]]; then
  echo "Config packages: $FLAKE_UPDATE_DIR/config-packages.txt"
fi
