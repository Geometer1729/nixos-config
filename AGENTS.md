# Agents.md

This repository is a NixOS configuration repo built with flakes, `nixos-unified`, NixOS modules, and home-manager modules.

The north star of everything here is declaritive configuration.
Nearly all configuration of this machine should come from this repo.

## Placement Rules

- Keep shared logic in `modules/`.
- Keep machine-specific logic in `configurations/`.
- Avoid hostname conditionals in shared modules.
- Put application-specific behavior in the relevant application module.
- When an application requires nixos + home-manager put it in nixos with a `home.nix` and `system.nix` similar to brave.
- Use the scripts option to manage any bash scripts.

## Pinning

Nothing may silently go stale: `nix flake update` must either move every external source or fail until someone updates it. The exceptions are the exact pins below (npm tarballs, GitLab releases, image digests), which `flake-repin` moves; `just update` and the `flake-update` command run it first.

- Prefer a nixpkgs or `nixpkgs-unstable` package over overriding a package's source.
- Pin other downloads as flake inputs (`flake = false` for non-flakes), not `fetchurl`/`fetchzip`/`fetchFromGitHub` with a hardcoded hash.
- Never lock a URL whose content changes (an npm dist-tag, a `latest` permalink): Nix locks it by content hash, so once it moves the input can't be fetched again and evaluation fails wherever the locked copy isn't in the store. Pin npm packages to their exact tarball with a trailing `# npm: <tag>` comment (`tarball+https://registry.npmjs.org/<package>/-/<file>.tgz`), and GitLab release assets to their release with `# gitlab: latest` (`file+https://gitlab.com/<project>/-/releases/<tag>/downloads/<file>`); `flake-repin` moves them to what the comment follows.
- Track a branch (locked by commit) or, for npm, a dist-tag via `flake-repin`, not a fixed tag or version, unless a check fails the build once it falls behind (like `linearis-npm`'s assertion). Release-branch refs (`26.05`) instead get a warning from `modules/nixos/base.nix` when they need bumping.
- A hardcoded hash is fine only when its source moves with a flake input, so a stale hash breaks the build (e.g. a Go `vendorHash`).
- Pin container images by digest in flake.nix's `pins` output, with a trailing `# docker: <tag>` comment that `flake-repin` moves the digest to (like `pins.foundryvtt-image`); a bare tag is pulled once and never again. Docker Hub's tag metadata changes on every pull, so it can't be an input.
- Whatever still can't move with the flake (in-repo lockfiles) is covered by the flake-update skill's stale-pin review.

## Hacks

A hack is anything that works around a bug, missing feature or limitation in something external (nixpkgs, an upstream program, OpenCode, a NixOS or home-manager module, firmware) and should go once that changes. Nothing may wait silently for its removal either.

- Mark each hack with one comment block directly above it, in the file's comment syntax (an HTML comment in Markdown). Its first line starts with `HACK:` and says what it works around and why; then a line starting `Upstream:` with the issue or PR (`owner/repo#N` or a URL) when one exists; then a line starting `Remove when:` with a checkable condition (a version, a release, an issue closing), never "eventually".
- A field runs until the next field, an empty comment line or the block's end; put further detail after an empty comment line.
- One marker per hack; don't cover several with one comment.
- When Nix can evaluate the condition (a package version, `lib.trivial.release`, a flake input's contents), also add a warning that fires once the hack can go: a `warnings` entry in the module, or `lib.warnIf` in an overlay (see `overlays/taskopen`). Warnings only, never assertions: a hack that has become removable must not block an update.
- `hacks` lists every marker with its condition and the state of its upstream issues; `hacks --check` fails on a marker without `Remove when:`. The flake-update skill reviews every hack on each update.

## Testing

- If you create a new file that must be visible to flakes, `git add` it before any build.
- Verify meaningful config changes before calling the work done.
- Default verification for NixOS changes is `just switch`. Don't use `test`: its generation is lost on reboot.
- Don't run `nh os switch` or `nixos-rebuild switch` yourself. They run activation under your shell, and restarting OpenCode or sshd kills it midway.

## Impermanence

A big part of keeping this machine declaritive is impermanence.
State is only allowed via a narrow whitelist to minimize the risk of
persistent configuration not controled by this config.

- Root is ephemeral.
- Only explicitly persisted paths survive reboot.
- New persistence mounts can hide old data rather than deleting it.
- If persisted data seems missing after activation, check whether it is hidden behind the mount.
- Changes that seem fine immediately after activation can still fail after the next boot if persistence is wrong.

## Useful Repo Facts

- `just` contains common project commands.
- `nix develop` enters the development shell.
- `durin` is the primary desktop (formerly `am`).
- `gimli` is the laptop (formerly `torag`).
- `narvi` is the always-on server (formerly `balrog`).

## Update Reports

Especially if I mention something used to work there's a good chance it was broken by a recent update. The ./update-reports directory may already contain helpful info.

## Failures

known failures (hopefully mostly warnings) are tracked in failures.md

## Pushing

It is usually appropriate to push as soon as a fix is confirmed (built, switched and checked); there is no need to ask first.
