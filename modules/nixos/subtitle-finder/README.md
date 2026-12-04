# Subtitle Finder TV integration

`narvi` serves the catalogue and handles title launches through the TV's paired
SSAP connection. The `subtitle-finder-tv` SOPS secret holds its host, MAC, and
pairing key. The installed `local.subtitlefinder` TV app opens the LAN website.

## Rooted TV access

The LG 86UR8000AUA was rooted on 2026-12-04, running webOS 10.3.2 / firmware
33.31.75. Homebrew Channel 0.8.0 provides root and startup persistence.

The `tv` ares device uses port 22, user `root`, and Brian's `~/.ssh/id_ed25519`.
Its public key is authorized on the TV. The workstation persists `~/.webos`.
To register another workstation, first authorize its public key on the TV,
then use its local private-key filename:

```sh
ares-setup-device --list
chmod u+w ~/.webos/tv/novacom-devices.json
ares-setup-device --add tv \
  --info "host=<TV_IP>" \
  --info "port=22" \
  --info "username=root" \
  --info "privatekey=id_ed25519"
ares-device -i -d tv
```

Use `--modify tv` instead of `--add tv` if it is already registered. The TV IP
is the `host` in `subtitle-finder-tv`.

Homebrew settings:

- SSH enabled; public-key authentication configured.
- Normal Telnet access disabled. Homebrew's emergency failsafe can still expose
  Telnet if startup fails; keep the TV on a trusted network.
- System updates blocked. Review firmware/root compatibility before deliberately
  updating, including the tradeoff of delaying LG security fixes.

**Do not install LG's Developer Mode app on the rooted TV.** It was removed by
the root installer. There is no developer-session renewal timer; the old
`devmodeToken` and `lg-devmode-key` credentials are not used by this module.

## Building and installing the subtitle app

On a workstation on the TV's LAN:

```sh
SITE_HOST=<narvi_LAN_IP> \
  nix run ~/conf#nixosConfigurations.narvi.config.scripts.subtitle-finder-tvapp.packages.subtitle-finder-tvapp
```

Pass an output directory after `--` to build an IPK without installing it.

## Recovery and provenance

Private backups, downloaded source, package hashes, and installation logs are in
`~/Documents/tv-root/2026-12-04_153411-0500/` on Brian's workstation. The subtitle
app's pre-root backup is `subtitle-app-before.tar.gz`. These are application and
configuration backups, not a complete firmware recovery image.

Rooting used ManifestBro commit
`0a568639f52c15c5c0368de8bd7476470fae274e` and the Homebrew Channel 0.8.0 IPK,
SHA-256 `44bbca8e7b86a2491ec3ffed0d469094602b9f965c6dbd05bac5899392bececa`.
The Telnet binary was extracted from that verified IPK rather than downloaded
from a moving branch.

Preserve root access and Homebrew Channel when troubleshooting app changes.
Never overwrite signed system partitions or treat a factory reset as a
guaranteed recovery method. Add launcher, telemetry, and player modifications
one at a time, with backups and a tested rollback for each.
