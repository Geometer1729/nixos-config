# Move the pins in flake.nix that `nix flake update` can't move, as `npm update`
# does for a package.json. Each is pinned to something immutable, with what to
# follow in a trailing comment:
#   name.url = "tarball+https://registry.npmjs.org/<package>/-/<file>.tgz"; # npm: <tag>
#   name.url = "file+https://gitlab.com/<project>/-/releases/<tag>/downloads/<file>"; # gitlab: latest
#   name = "docker.io/<repo>@sha256:<digest>"; # docker: <tag>
# A moving URL (an npm dist-tag, a `latest` permalink, a Docker Hub tag) can't be
# the input itself: Nix locks it by content hash, so once it moves the lock can't
# be fetched again.
usage() {
  echo "Usage: flake-repin [flake-path]"
  echo "Repins every '# npm:', '# gitlab:' and '# docker:' pin in flake.nix to what it follows now, then locks them."
}
case "${1-}" in
  -h | --help) usage; exit 0 ;;
  -*) usage >&2; exit 2 ;;
esac
flake=${1:-.}
file="$flake/flake.nix"
[[ -f "$file" ]] || { echo "No flake.nix in $flake" >&2; exit 1; }

npm='^[[:space:]]*([A-Za-z0-9_-]+)\.url[[:space:]]*=[[:space:]]*"tarball\+(https://registry\.npmjs\.org/(.+)/-/[^"]+\.tgz)";[[:space:]]*#[[:space:]]*npm:[[:space:]]*([^[:space:]]+)'
gitlab='^[[:space:]]*([A-Za-z0-9_-]+)\.url[[:space:]]*=[[:space:]]*"file\+(https://gitlab\.com/([^"]+)/-/releases/([^/"]+)/downloads/[^"]+)";[[:space:]]*#[[:space:]]*gitlab:[[:space:]]*latest'
docker='^[[:space:]]*([A-Za-z0-9_.-]+)[[:space:]]*=[[:space:]]*"(docker\.io/([^"@]+)@sha256:[0-9a-f]+)";[[:space:]]*#[[:space:]]*docker:[[:space:]]*([^[:space:]]+)'

content=$(<"$file")
found=0 changed=0
# repin <name> <pinned> <current> <pinned shown> <current shown>: replace the
# quoted pin wherever it appears.
repin() {
  found=$((found + 1))
  if [[ "$3" == "$2" ]]; then
    echo "$1: $4 is current"
  else
    echo "$1: $4 -> $5"
    content=${content//"\"$2\""/"\"$3\""}
    changed=$((changed + 1))
  fi
}
while IFS= read -r line; do
  if [[ "$line" =~ $npm ]]; then
    input=${BASH_REMATCH[1]} pinned=${BASH_REMATCH[2]} package=${BASH_REMATCH[3]} tag=${BASH_REMATCH[4]}
    current=$(curl -fsS "https://registry.npmjs.org/$package/$tag" | jq -er .dist.tarball)
    repin "$input ($package@$tag)" "tarball+$pinned" "tarball+$current" "${pinned##*/}" "${current##*/}"
  elif [[ "$line" =~ $gitlab ]]; then
    input=${BASH_REMATCH[1]} pinned=${BASH_REMATCH[2]} project=${BASH_REMATCH[3]} tag=${BASH_REMATCH[4]}
    latest=$(curl -fsSL "https://gitlab.com/api/v4/projects/${project//\//%2F}/releases/permalink/latest" | jq -er .tag_name)
    repin "$input ($project@latest)" "file+$pinned" "file+${pinned/"/-/releases/$tag/"/"/-/releases/$latest/"}" "$tag" "$latest"
  elif [[ "$line" =~ $docker ]]; then
    input=${BASH_REMATCH[1]} pinned=${BASH_REMATCH[2]} repo=${BASH_REMATCH[3]} tag=${BASH_REMATCH[4]}
    digest=$(curl -fsS "https://hub.docker.com/v2/repositories/$repo/tags/$tag" | jq -er .digest)
    repin "$input ($repo:$tag)" "$pinned" "docker.io/$repo@$digest" "${pinned##*@}" "$digest"
  fi
done <<<"$content"

if ((found == 0)); then
  echo "No '# npm:', '# gitlab:' or '# docker:' pins in $file" >&2
  exit 1
fi
if ((changed > 0)); then
  printf '%s\n' "$content" >"$file"
  # Locks the changed URLs and leaves every other input where it is.
  nix flake lock "$flake"
fi
