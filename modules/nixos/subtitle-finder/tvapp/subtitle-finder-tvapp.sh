#!/usr/bin/env bash
# Builds the TV app (.ipk) and installs it on the TV, or with OUT_DIR only writes the package there.
# Usage: SITE_HOST=<narvi's LAN address> subtitle-finder-tvapp [OUT_DIR]
# Run it from a machine on the LAN; the module doesn't install it anywhere:
#   SITE_HOST=... nix run ~/conf#nixosConfigurations.narvi.config.scripts.subtitle-finder-tvapp.packages.subtitle-finder-tvapp
# The TV's DNS doesn't resolve "narvi", so the app gets narvi's address at build time.
# Installing uses the rooted TV's ares-cli device "tv": port 22, user root,
# with ~/.ssh/id_ed25519 authorized on the TV. See ../README.md.
#
# HACK: ares-cli copies its device list from the Nix store read-only; chmod u+w
# ~/.webos/tv/novacom-devices.json before the first ares-setup-device.
# Remove when: nixpkgs' ares-cli (3.2.6 now) leaves ~/.webos/tv/novacom-devices.json
# writable, or ares-setup-device succeeds without the chmod (also in ../README.md).

: "${SITE_HOST:?set SITE_HOST to the address the TV reaches narvi at}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/app"
mkdir "$app"
# Writable copies: ares-package writes to appinfo.json, and the sources are read-only in the store.
install -m 644 "$TVAPP_SRC/appinfo.json" "$app/"
sed "s|__SITE_HOST__|$SITE_HOST|" "$TVAPP_SRC/index.html" > "$app/index.html"

# 字幕 ("subtitles") in white on the app's dark background.
icon() {
  magick -size "$1x$1" xc:none -fill '#1c1c1c' \
    -draw "roundrectangle 0,0 $(($1 - 1)),$(($1 - 1)) $(($1 / 6)),$(($1 / 6))" \
    -font "$ICON_FONT" -pointsize "$(($1 * 36 / 100))" -fill white -gravity center -annotate +0+0 '字幕' \
    "$app/$2"
}
icon 80 icon.png
icon 130 largeIcon.png

out=${1:-$work/out}
mkdir -p "$out"
ares-package --outdir "$out" "$app"
if (($#)); then
  exit 0
fi

ipks=("$out"/*.ipk)
ares-install --device tv "${ipks[0]}"
ares-launch --device tv local.subtitlefinder
