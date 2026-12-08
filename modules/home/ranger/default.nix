{ pkgs, ... }:
let
  ranger-patched = pkgs.ranger.overrideAttrs (old: {
    # HACK: ranger's kitty file probe sends the optional S (size), which Ghostty
    # 1.3.x fails to read exactly, so image previews break; omitting it keeps
    # the probe working.
    # Upstream: ghostty-org/ghostty#13892, ranger/ranger#3203
    # Remove when: every host runs Ghostty >= 1.4.0 (its release notes list the
    # exact-S fix, ghostty-org/ghostty#13892) and ranger previews work without it.
    #
    # Upstream ranger has kitty graphics through tmux since 2026-09 (the patch
    # this replaced). --replace-fail breaks the build once upstream changes the
    # probe: then check whether Ghostty previews still need this.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace ranger/ext/img_display.py \
        --replace-fail "{'a': 'q', 'i': 1, 'f': 24, 't': 'f', 's': 1, 'v': 1, 'S': 3}" \
                       "{'a': 'q', 'i': 1, 'f': 24, 't': 'f', 's': 1, 'v': 1}"
    '';
  });
in
{
  home.packages = [ ranger-patched ];

  keyHelp.ranger = {
    match.process = "(^|/)\\.?ranger(-wrapped)?( |$)";
    binds = [{
      key = "?";
      description = "Help: m man page, k keys, c commands";
      keys = [ "Escape" "?" ];
    }];
  };

  xdg.configFile."ranger/rc.conf".text = ''
    set preview_images true
    set preview_images_method kitty
  '';
}
