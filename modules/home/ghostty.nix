{ pkgs, ... }:
{
  programs.ghostty = {
    enable = true;
    settings = {
      window-padding-x = 3;
      window-padding-y = 3;
      command = "${pkgs.tmux}/bin/tmux";
      window-theme = "ghostty";
      gtk-titlebar = false;
      confirm-close-surface = false;
      # tmux 3.8 reports the active pane's directory to ghostty (OSC 7), so
      # inheriting would open every new window in the focused pane's directory.
      window-inherit-working-directory = false;
      # HACK: Ghostty's io_uring backend (libxev) waits on the pty in a way the
      # kernel counts as IO wait, which fakes disk pressure in PSI and top.
      # epoll has no noticeable cost for a terminal.
      # Upstream: mitchellh/libxev#216
      # Remove when: mitchellh/libxev#216 is fixed and the fix is in the packaged Ghostty.
      async-backend = "epoll";
    };
  };
}
