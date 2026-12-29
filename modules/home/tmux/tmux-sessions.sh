# Usage: tmux-sessions save|restore|track
# Brings tmux sessions back after a reboot with their name, directory and
# workspace; nothing inside them. Each session keeps its workspace in its
# @workspace option, set by `track` while Hyprland runs, so nothing has to be
# reconstructed at logout.
#
#   save     write every session with a workspace to sessions.tsv
#   restore  recreate missing sessions from sessions.tsv (tmux.service)
#   track    open windows for restored sessions, then follow Hyprland's
#            window events to keep @workspace current (tmux-terminals.service)
file=${XDG_STATE_HOME:-$HOME/.local/state}/tmux/sessions.tsv

save() {
  local sessions
  # Logout tears sessions down; a save then would drop them.
  systemctl --user --quiet is-active graphical-session.target || return 0
  sessions=$(tmux list-sessions -F '#{session_name}	#{@workspace}	#{pane_current_path}' 2>/dev/null |
    awk -F'\t' '$2 != ""') || return 0
  [[ -n $sessions ]] || return 0
  mkdir -p "${file%/*}"
  printf '%s\n' "$sessions" >"$file.tmp"
  mv "$file.tmp" "$file"
}

restore() {
  local name workspace dir
  [[ -s $file ]] || return 0
  # tmux.service starts the server alongside this; wait until it answers.
  for _ in {1..50}; do
    tmux show-options -gv exit-empty >/dev/null 2>&1 && break
    sleep 0.1
  done
  while IFS=$'\t' read -r name workspace dir; do
    tmux has-session -t "=$name" 2>/dev/null && continue
    [[ -d $dir ]] || dir=$HOME
    tmux new-session -d -s "$name" -c "$dir"
    tmux set-option -t "=$name:" @workspace "$workspace"
    tmux set-option -t "=$name:" @open-window 1
    echo "Restored $name in $dir"
  done <"$file"
}

# Record each tmux window's workspace on its session. Terminals are titled
# tmux:<session> (set-titles); scratchpads are titled after themselves and
# live on special workspaces, so they are never recorded.
record() {
  local session workspace
  while IFS=$'\t' read -r session workspace; do
    tmux set-option -t "=$session:" @workspace "$workspace" 2>/dev/null || true
  done < <(hyprctl clients -j | jq -r '.[]
    | select(.workspace.id > 0 and (.class | ascii_downcase | contains("ghostty")) and (.title | startswith("tmux:")))
    | [(.title | ltrimstr("tmux:")), .workspace.id] | @tsv')
  save
}

track() {
  local id session workspace event
  # Attach by session ID: direnv can rename a restored session as soon as its
  # shell starts, before the terminal attaches. Single-instance Ghostty can
  # hand a window to an instance that is still starting at login, and it
  # never appears.
  while IFS=$'\t' read -r id session workspace; do
    tmux set-option -t "$id" -u @open-window
    hyprctl dispatch "hl.dsp.exec_cmd([==[$(command -v ghostty) --gtk-single-instance=false -e $(command -v tmux) attach-session -t $(printf '%q' "$id")]==], { workspace = \"$workspace silent\" })" >/dev/null
    echo "Opened $session on workspace $workspace"
  done < <(tmux list-sessions -F '#{session_id}	#{session_name}	#{@workspace}	#{@open-window}' 2>/dev/null |
    awk -F'\t' -v OFS='\t' '$4 == 1 { print $1, $2, $3 }')

  record
  while IFS= read -r event; do
    case $event in
      openwindow\>\>* | movewindowv2\>\>* | windowtitlev2\>\>*) record ;;
    esac
  done < <(socat -U - "UNIX-CONNECT:$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock")
}

case ${1-} in
  save | restore | track) "$1" ;;
  *)
    echo "Usage: tmux-sessions save|restore|track" >&2
    exit 2
    ;;
esac
