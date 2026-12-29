# Usage: nixpkgs-changelog OLD_REV NEW_REV OUTDIR [FLAKE]
# Splits the nixpkgs commits OLD_REV..NEW_REV, from the shared clone at
# $NIXPKGS_REPO (default ~/Code/nixpkgs), for the flake-update skill's review:
#   packages.txt   the pname of every system and Home Manager package on every host
#   matched.tsv    sha, package (or BREAKING), subject: commits naming an installed
#                  package, or saying breaking/deprecated
#   unmatched.tsv  sha, subject: every other commit
#   batches/       unmatched.tsv in batches of 100, one per review subagent
#   summary.json   revisions and counts
# Fails rather than write a partial range.
old=${1:?usage: nixpkgs-changelog OLD_REV NEW_REV OUTDIR [FLAKE]}
new=${2:?usage: nixpkgs-changelog OLD_REV NEW_REV OUTDIR [FLAKE]}
out=${3:?usage: nixpkgs-changelog OLD_REV NEW_REV OUTDIR [FLAKE]}
flake=$(realpath "${4:-.}")
repo=${NIXPKGS_REPO:-$HOME/Code/nixpkgs}
mkdir -p "$out"
rm -rf "$out/batches"

# Evaluation errors fail here: a partial list would silently move commits
# into the unmatched batches.
nix eval --json "$flake#nixosConfigurations" --apply '
  hosts: map (package: package.pname or (builtins.parseDrvName package.name).name)
    (builtins.concatMap
      (host: host.config.environment.systemPackages
        ++ builtins.concatMap (user: user.home.packages)
          (builtins.attrValues (host.config.home-manager.users or { })))
      (builtins.attrValues hosts))' |
  jq -r '.[] | ascii_downcase' | sort -u >"$out/packages.txt"

remote=$(git -C "$repo" remote get-url origin)
if [[ ! $remote =~ github\.com[:/]NixOS/nixpkgs(\.git)?$ ]]; then
  echo "$repo is not a clone of NixOS/nixpkgs (origin: $remote)" >&2
  exit 1
fi
# Keep it a full clone: in a blob:none clone every reviewer's `git show`
# fetches a pack, and thousands of packs trigger full repacks.
for rev in "$old" "$new"; do
  git -C "$repo" cat-file -e "$rev^{commit}" 2>/dev/null || git -C "$repo" fetch --no-tags origin "$rev"
done
if ! git -C "$repo" merge-base --is-ancestor "$old" "$new"; then
  echo "$old is not an ancestor of $new; a release bump has no commit range" >&2
  exit 1
fi

# Topological order keeps related commits in the same batch.
git -C "$repo" log --reverse --topo-order --format='%H%x09%s' "$old..$new" >"$out/commits.tsv"
: >"$out/matched.tsv"
: >"$out/unmatched.tsv"
# A subject names its package before the colon: `nixos/foo:`,
# `python3Packages.foo:`, `vimPlugins.foo:` or `foo:`.
awk -F'\t' -v OFS='\t' -v matched="$out/matched.tsv" -v unmatched="$out/unmatched.tsv" '
  FILENAME == ARGV[1] { installed[$0] = 1; next }
  {
    subject = tolower($2)
    package = subject
    sub(/:.*/, "", package)
    gsub(/^ +| +$/, "", package)
    sub(/^nixos\//, "", package)
    sub(/^[a-z0-9]*(packages|plugins)\./, "", package)
    if (package in installed) print $1, package, $2 >matched
    else if (subject ~ /breaking|deprecat/) print $1, "BREAKING", $2 >matched
    else print $1, $2 >unmatched
  }' "$out/packages.txt" "$out/commits.tsv"
mkdir -p "$out/batches"
split -d -a 3 -l 100 "$out/unmatched.tsv" "$out/batches/batch-"

jq -n --arg old "$old" --arg new "$new" \
  --argjson commits "$(wc -l <"$out/commits.tsv")" \
  --argjson matched "$(wc -l <"$out/matched.tsv")" \
  --argjson unmatched "$(wc -l <"$out/unmatched.tsv")" \
  --argjson batches "$(find "$out/batches" -type f | wc -l)" \
  --argjson packages "$(wc -l <"$out/packages.txt")" \
  '{old_rev: $old, new_rev: $new, commits: $commits, matched: $matched,
    unmatched: $unmatched, batches: $batches, packages: $packages}' >"$out/summary.json"
cat "$out/summary.json"
