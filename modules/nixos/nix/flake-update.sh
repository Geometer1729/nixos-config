# Usage: flake-update OUTDIR [FLAKE]
# Moves every input of FLAKE (default .): repins the exact pins (flake-repin),
# runs `nix flake update`, and writes the evidence the flake-update skill
# reviews to OUTDIR:
#   old-flake.lock  the lock before the update
#   repin.log       flake-repin's output: npm, GitLab-release and Docker pins
#   inputs.json     every top-level input whose locked content changed
#   nixpkgs/        the stable nixpkgs range split by nixpkgs-changelog, or on a
#                   release bump the new release's notes
out=${1:?usage: flake-update OUTDIR [FLAKE]}
flake=$(realpath "${2:-.}")
repo=${NIXPKGS_REPO:-$HOME/Code/nixpkgs}
[[ -f $flake/flake.lock ]] || { echo "No flake.lock in $flake" >&2; exit 1; }
mkdir -p "$out"
cp "$flake/flake.lock" "$out/old-flake.lock"

flake-repin "$flake" | tee "$out/repin.log"
nix flake update --flake "$flake"

# An input changed when its content (narHash) did, which also catches npm and
# file pins whose URL moved. Git inputs are identified by revision, the rest by URL.
jq -n --slurpfile old "$out/old-flake.lock" --slurpfile new "$flake/flake.lock" '
  def inputs($lock): $lock.nodes.root.inputs
    | with_entries(select(.value | type == "string") | .value = $lock.nodes[.value]);
  def source: if . == null then null else
    {rev: .locked.rev, ref: .original.ref, url: .locked.url,
     repo: (if .locked.owner then "\(.locked.owner)/\(.locked.repo)" else null end)} end;
  inputs($old[0]) as $o | inputs($new[0]) as $n
  | [($o + $n | keys[]) as $name
     | select($o[$name].locked.narHash != $n[$name].locked.narHash)
     | {name: $name, type: ($n[$name] // $o[$name]).locked.type,
        old: ($o[$name] | source), new: ($n[$name] | source)}
     | if .type == "github" and .old and .new
       then .compare = "https://github.com/\(.new.repo)/compare/\(.old.rev)...\(.new.rev)"
       else . end]' >"$out/inputs.json"

echo
echo "Changed inputs ($out/inputs.json):"
jq -r '.[] | "  \(.name): \(.old | if . then .rev // .url else "(added)" end) -> \(.new | if . then .rev // .url else "(removed)" end)"
  + (if .old.ref != .new.ref then "  [ref \(.old.ref) -> \(.new.ref)]" else "" end)
  + (if .old and .new and (.old.rev // .old.url) == (.new.rev // .new.url)
     then "  [content changed at the same URL]" else "" end)' "$out/inputs.json"

IFS=$'\t' read -r old_rev old_ref new_rev new_ref < <(jq -r \
  '.[] | select(.name == "nixpkgs" and .old and .new) | [.old.rev, .old.ref, .new.rev, .new.ref] | @tsv' \
  "$out/inputs.json") || exit 0

echo
if [[ $old_ref == "$new_ref" ]]; then
  nixpkgs-changelog "$old_rev" "$new_rev" "$out/nixpkgs" "$flake"
  exit
fi

# A release bump (nixos-26.05 -> nixos-26.11) has no commit range across the
# branches; the new release's notes are reviewed instead.
release=$(sed -n 's/.*[^0-9]\([0-9][0-9]\)\.\([0-9][0-9]\)$/\1\2/p' <<<"$new_ref")
[[ -n $release ]] || { echo "No release number in nixpkgs ref $new_ref" >&2; exit 1; }
mkdir -p "$out/nixpkgs"
git -C "$repo" cat-file -e "$new_rev^{commit}" 2>/dev/null || git -C "$repo" fetch --no-tags origin "$new_rev"
for notes in "nixos/doc/manual/release-notes/rl-$release.section.md" "doc/release-notes/rl-$release.section.md"; do
  git -C "$repo" show "$new_rev:$notes" >"$out/nixpkgs/${notes%%/*}-rl-$release.md"
done
echo "nixpkgs release bump $old_ref -> $new_ref; release notes:"
ls "$out"/nixpkgs/*-rl-"$release".md
