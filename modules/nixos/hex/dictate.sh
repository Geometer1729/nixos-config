#!/usr/bin/env bash
# Push-to-talk dictation through Hex: `dictate start` on key press, `dictate stop` on release.
# The transcript goes where the press was, so focus can move on before it arrives:
# straight into the prompt of an OpenCode TUI in that tmux pane, otherwise pasted
# only if that window still has focus, and left on the clipboard if not.
# OpenCode over ssh pastes the remote machine's clipboard; opencode-remote runs
# the TUI here instead, so its prompt gets the transcript directly.
# `dictate start task` instead adds the transcript as a Taskwarrior task.

state="$XDG_RUNTIME_DIR/dictation"
target="$state/target"
# Media players that start paused, for stop to resume.
paused="$state/paused"

notify() {
  notify-send --app-name=Hex "$@"
}

# Pauses whatever plays so the microphone doesn't hear it.
pause_media() {
  local player
  : > "$paused"
  while read -r player; do
    if [[ "$(playerctl --player="$player" status 2> /dev/null)" == Playing ]] \
      && playerctl --player="$player" pause 2> /dev/null; then
      printf '%s\n' "$player" >> "$paused"
    fi
  done < <(playerctl --list-all 2> /dev/null)
}

resume_media() {
  [[ -f "$paused" ]] || return 0
  local player
  while read -r player; do
    playerctl --player="$player" play 2> /dev/null || true
  done < "$paused"
  rm -f "$paused"
}

# The focused window's address and, for a Ghostty window titled after its tmux
# session (as opencode-focus assumes), that session's active pane.
focused() {
  local window session pid client name pane=""
  window=$(hyprctl activewindow -j)
  if jq -e '.class // "" | ascii_downcase | contains("ghostty")' <<< "$window" > /dev/null; then
    session=$(jq -r '.title' <<< "$window")
    session=${session#tmux:}
    pid=$(jq -r '.pid' <<< "$window")
    # An ssh window's remote tmux titles it the same way, so the session must
    # have a local client this window's Ghostty started; else the transcript
    # would go to a local session that only shares the remote one's name.
    while read -r client name; do
      if [[ "$name" == "$session" && "$(ps -o ppid= -p "$client" | tr -d ' ')" == "$pid" ]]; then
        pane=$(tmux display-message -p -t "=$session:" '#{pane_id}')
        break
      fi
    done < <(tmux list-clients -F '#{client_pid} #{session_name}' 2> /dev/null)
  fi
  printf '%s %s\n' "$(jq -r '.address // ""' <<< "$window")" "$pane"
}

# Returns 2 when no OpenCode TUI listens in the pane, 1 when it could not take the text.
deliver() {
  # Must match socketPath in the OpenCode dictation plugin.
  local socket="$XDG_RUNTIME_DIR/opencode-dictation-${1#%}.sock" reply
  [[ -S "$socket" ]] || return 2
  # A killed TUI leaves its socket refusing connections, and pane IDs restart with tmux.
  reply=$(printf '%s' "$2" | socat -t 5 - "UNIX-CONNECT:$socket" 2> /dev/null) || return 2
  [[ "$reply" == ok ]]
}

paste() {
  local keys=()
  # HACK: wtype numbers its keymap from evdev code 1 in order of first use, so V
  # lands on some other keycode; releasing unused placeholders first puts V on KEY_V,
  # so Hyprland's binds read it as V, as Hex's own paste does.
  # Remove when: nixpkgs' wtype (0.5 now) types each key on its own evdev keycode.
  for i in {0..45}; do
    keys+=(-p "$(printf 'U%04X' $((0x2460 + i)))")
  done
  if jq -e '.paste_with_shift' "$HOME/.local/share/hex/settings.json" > /dev/null 2>&1; then
    keys+=(-M ctrl -M shift -k v -m shift -m ctrl)
  else
    keys+=(-M ctrl -k v -m ctrl)
  fi
  # HACK: GTK 3 skips the final keycode of wtype's keymap when looking up shortcuts,
  # so end with a throwaway key.
  # Remove when: Ctrl+V typed by wtype without the trailing VoidSymbol pastes in a GTK 3 app.
  keys+=(-p VoidSymbol)
  wtype "${keys[@]}"
}

add_task() {
  # Hex ends sentences with a period, which a task description doesn't want.
  local description=${1%.} errors
  if ! errors=$(task add -- "$description" 2>&1); then
    printf '%s' "$1" | wl-copy
    notify --urgency=critical "Task not created, dictation copied" "$errors"
    return 1
  fi
  # No ID: the next garbage collection can renumber it.
  notify "Task created" "$description"
}

start() {
  mkdir -p "$state"
  rm -f "$target"
  local where errors
  if [[ "${1:-}" == task ]]; then
    where=task
  else
    where=$(focused)
  fi
  pause_media
  if ! errors=$(hex dictation start 2>&1 > /dev/null); then
    resume_media
    notify --urgency=critical "Dictation failed" "$errors"
    exit 1
  fi
  printf '%s\n' "$where" > "$target"
}

stop() {
  # A quick tap can release before start has recorded where it was.
  for _ in {1..40}; do
    [[ -f "$target" ]] && break
    sleep 0.05
  done
  [[ -f "$target" ]] || exit 0
  local where address pane errors text status=0
  where=$(< "$target")
  rm -f "$target"
  read -r address pane <<< "$where"

  errors=$(mktemp)
  trap 'rm -f "$errors"' EXIT
  text=$(hex dictation stop --print 2> "$errors") || status=$?
  resume_media
  case "$status" in
    0) ;;
    # No speech was heard.
    4) exit 0 ;;
    *)
      notify --urgency=critical "Dictation failed" "$(< "$errors")"
      exit "$status"
      ;;
  esac

  if [[ "$where" == task ]]; then
    add_task "$text"
    exit
  fi

  if [[ -n "$pane" ]]; then
    status=0
    deliver "$pane" "$text" || status=$?
    case "$status" in
      0) exit 0 ;;
      1)
        printf '%s' "$text" | wl-copy
        notify "Dictation copied" "OpenCode had no text field focused: $text"
        exit 0
        ;;
    esac
  fi

  printf '%s' "$text" | wl-copy
  if [[ -n "$address" && "$(focused)" == "$where" ]]; then
    paste
  else
    notify "Dictation copied" "Focus moved, so it was not pasted: $text"
  fi
}

case "${1:-}" in
  start) start "${2:-}" ;;
  stop) stop ;;
  *)
    echo "usage: dictate start [task] | dictate stop" >&2
    exit 2
    ;;
esac
