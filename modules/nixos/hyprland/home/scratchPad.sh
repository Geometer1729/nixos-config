# Usage: scratchPad NAME [toggle|show|hide]
# A scratchpad is the tmux session NAME in a Ghostty window titled NAME on the
# special workspace special:NAME; window rules in hyprland.nix place, float and
# size it. `sp` is a shell; the others run the program NAME.
name=$1
action=${2:-toggle}

window=$(hyprctl clients -j | jq -r --arg title "$name" 'first(.[] | select(.title == $title) | .address) // empty')

visible() {
  hyprctl monitors -j | jq -e --arg workspace "special:$name" 'any(.[]; .specialWorkspace.name == $workspace)' >/dev/null
}

case $action in
  hide)
    [[ -z $window ]] || hyprctl dispatch "hl.dsp.window.close({ window = \"address:$window\" })" >/dev/null
    exit 0
    ;;
  show) ! visible || exit 0 ;;
esac

# Create the session before the window, so callers can use it straight away.
if ! tmux has-session -t "=$name" 2>/dev/null; then
  if [[ $name == sp ]]; then
    tmux new-session -d -s "$name"
  else
    tmux new-session -d -s "$name" "$name"
  fi
fi

hyprctl dispatch "hl.dsp.workspace.toggle_special(\"$name\")" >/dev/null
if [[ -z $window ]]; then
  hyprctl dispatch "hl.dsp.exec_cmd([==[$(command -v ghostty) --title=$name -e $(command -v tmux) attach-session -t =$name]==])" >/dev/null
elif visible; then
  # Refit to the monitor it was summoned on, which may differ in size.
  hyprctl dispatch "function()
    local monitor = hl.get_active_monitor()
    local window = \"address:$window\"
    hl.dispatch(hl.dsp.window.resize({ x = monitor.width / monitor.scale / 2, y = monitor.height / monitor.scale / 2, window = window }))
    hl.dispatch(hl.dsp.window.center({ window = window }))
  end" >/dev/null
fi
