# Usage: recover-swaps [--check]
# Goes through Neovim swap files left by editors that are no longer running,
# as listed by `nvim -r`; swaps of a running Neovim are skipped.
#   unmodified          nothing to recover: deleted
#   modified, a file    opens the file; Recover.vim offers compare, recover or delete
#   modified, no name   opens the recovered buffer, then asks whether to delete the swap
# A swap is only ever deleted when it is unmodified or on request.
# --check sends a notification when any swap needs attention (run at login).
swaps=${XDG_STATE_HOME:-$HOME/.local/state}/nvim/swap

# One line per swap of a stopped Neovim: swap file, file name, modified (yes/no).
stale() {
  nvim -r 2>&1 </dev/null | awk -v OFS='\t' '
    /^[0-9]+\. / { sub(/^[0-9]+\. +/, ""); swap = $0 }
    /^ +file name: / { sub(/^ +file name: /, ""); name = $0 }
    /^ +modified: / { modified = tolower($2) }
    /^ +process ID: / && !/STILL RUNNING/ { print swap, name, modified }'
}

if [[ ${1-} == --check ]]; then
  count=$(stale | grep -c . || true)
  if ((count > 0)); then
    notify-send -u normal -i text-editor "Neovim swap files" \
      "$count swap file(s) from editors that are no longer running. Run recover-swaps to handle them."
  fi
  exit 0
fi

# Launched without a terminal (a launcher): open one.
if [[ -z ${TERM-} || $TERM == dumb ]]; then
  exec ghostty -e "$0" "$@"
fi

mapfile -t entries < <(stale)
if ((${#entries[@]} == 0)); then
  echo "No swap files from stopped editors."
  exit 0
fi

for entry in "${entries[@]}"; do
  IFS=$'\t' read -r swap name modified <<<"$entry"
  path=$swaps/$swap
  if [[ $modified == no ]]; then
    echo "Deleting $swap: no unsaved changes"
    rm -f "$path"
  elif [[ $name != "[No Name]" ]]; then
    name=${name/#\~$USER/$HOME}
    name=${name/#\~/$HOME}
    echo "Opening $name; Recover.vim offers to compare, recover or delete its swap"
    # Our shortmess has A, which skips SwapExists and so Recover.vim's prompt.
    # shellcheck disable=SC2016 # Neovim expands $RECOVER_FILE, not the shell
    RECOVER_FILE=$name nvim -c 'set shortmess-=A' \
      -c 'execute "edit" fnameescape($RECOVER_FILE)' </dev/tty
  else
    echo "Opening the recovered unnamed buffer from $swap; save anything you want to keep"
    nvim -r "$path" </dev/tty
    read -r -p "Delete $swap? [y/N] " answer </dev/tty
    [[ $answer == [yY]* ]] && rm -f "$path"
  fi
done
