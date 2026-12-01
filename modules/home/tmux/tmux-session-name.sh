# Usage: tmux-session-name [DIR]
# The tmux session a directory belongs to: its repository's main checkout, so
# every worktree of a repo shares one session, else the directory itself.
# Prints the name (tmux forbids . and :) or, with --root, the directory.
root_only=''
if [[ ${1-} == --root ]]; then
  root_only=1
  shift
fi
dir=$(realpath "${1:-$PWD}")

root=$dir
if common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  # A submodule's or bare repo's common dir isn't inside a checkout.
  if [[ $common == */.git ]]; then
    root=${common%/.git}
  else
    root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || root=$dir
  fi
fi

if [[ -n $root_only ]]; then
  printf '%s\n' "$root"
else
  name=${root##*/}
  printf '%s\n' "${name//[.:]/-}"
fi
