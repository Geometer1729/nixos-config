{ pkgs, ... }:
let
  ranger-patched = pkgs.ranger.overrideAttrs (old: {
    # Upstream ranger has kitty graphics through tmux since 2026-09 (the patch
    # this replaced). Its file probe still sends the optional S (size), which
    # Ghostty 1.3.1 fails to read exactly; omitting it keeps the probe working.
    # --replace-fail breaks the build once upstream changes the probe: then
    # check whether Ghostty previews still need this.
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
