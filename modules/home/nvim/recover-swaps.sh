# Usage: recover-swaps [--check]
# Goes through Neovim swap files left by editors that are no longer running,
# as listed by `nvim -r`; swaps of a running Neovim are skipped.
#   unmodified          nothing to recover: deleted
#   same as the file    nothing to recover: deleted
#   modified, a file    opens a diff, no questions asked: the file on disk on the
#                       left, the recovered text on the right.
#                         :w        saves the right side; the swap is deleted
#                         :Discard  leaves the file as it is; the swap is deleted
#                         :q!       leaves both for next time
#   modified, no name   opens the recovered buffer, then asks whether to delete the swap
# A swap is only ever deleted when it holds nothing new or on request.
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

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Run in the Neovim that has the file open; creates "done" once the swap can go.
cat >"$tmp/diff.lua" <<'EOF_LUA'
local dir = vim.env.RECOVER_DIR
local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
local disk = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
local filetype = vim.bo[buf].filetype
local function done() vim.fn.writefile({}, dir .. "/done") end

-- This is not a session to come back to: don't save it over the directory's own.
pcall(vim.api.nvim_del_augroup_by_name, "auto-session-checkpoint")
require("auto-session.config").auto_save = false

vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn.readfile(dir .. "/recovered"))
vim.wo[win].winbar = "RECOVERED   :w keep   :Discard drop   :q! later"
vim.cmd.diffthis()

vim.cmd("leftabove vnew")
vim.api.nvim_buf_set_lines(0, 0, -1, false, disk)
vim.bo.syntax = filetype -- not filetype: vimwiki's plugins fail without a file
vim.bo.buftype = "nofile"
vim.bo.bufhidden = "wipe"
vim.bo.swapfile = false
vim.bo.modifiable = false
vim.wo.winbar = "ON DISK"
vim.cmd.diffthis()
vim.api.nvim_set_current_win(win)

vim.api.nvim_create_autocmd("BufWritePost", { buffer = buf, callback = done })
vim.api.nvim_buf_create_user_command(buf, "Discard", function()
  done()
  vim.cmd("qall!")
end, {})
-- Closing the recovered side closes the diff.
vim.api.nvim_create_autocmd("WinClosed", {
  pattern = tostring(win),
  callback = function() vim.schedule(function() vim.cmd("qall") end) end,
})
EOF_LUA

for entry in "${entries[@]}"; do
  IFS=$'\t' read -r swap name modified <<<"$entry"
  path=$swaps/$swap
  if [[ $modified == no ]]; then
    echo "Deleting $swap: no unsaved changes"
    rm -f "$path"
  elif [[ $name != "[No Name]" ]]; then
    name=${name/#\~$USER/$HOME}
    name=${name/#\~/$HOME}
    rm -f "$tmp/recovered" "$tmp/done"
    nvim --clean --headless -n -r "$path" -c "write! $tmp/recovered" -c 'qall!' &>"$tmp/log" </dev/null || true
    if [[ ! -e $tmp/recovered ]]; then
      echo "Could not recover $swap, kept it:"
      cat "$tmp/log"
    elif cmp -s "$tmp/recovered" "$name"; then
      echo "Deleting $swap: $name already has its text"
      rm -f "$path"
    else
      RECOVER_DIR=$tmp nvim -S "$tmp/diff.lua" "$name" </dev/tty || true
      if [[ -e $tmp/done ]]; then
        rm -f "$path"
        echo "Done with $name, deleted its swap"
      else
        echo "Kept $swap: nothing was saved or discarded"
      fi
    fi
  else
    echo "Opening the recovered unnamed buffer from $swap; save anything you want to keep"
    nvim -r "$path" </dev/tty
    read -r -p "Delete $swap? [y/N] " answer </dev/tty
    [[ $answer == [yY]* ]] && rm -f "$path"
  fi
done
