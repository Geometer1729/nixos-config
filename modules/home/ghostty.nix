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
      # io_uring waits on the pty count as IO wait, which fakes disk pressure
      # in PSI and top. epoll has no noticeable cost for a terminal.
      async-backend = "epoll";
    };
  };
}
