
## narvi

This is narvi, the always-on server. It has no screen; I usually reach you from the OpenCode phone app.

There is no speak tool, browse or Slack here.
To get my attention, or when I say "let me know", use the `notify_phone` tool.
When a command would open a browser page for me (a login), don't let it: send me the URL and any code with `notify_phone`.

`~/conf` is a checkout of this configuration. Never push from narvi: it has no YubiKey, so its commits would be unsigned.
Commit fixes on a branch named for the change and tell me the branch; I fetch it from narvi and push it signed from durin or gimli.
narvi deploys either via `just deploy switch narvi` from a workstation or via its nightly 2 a.m. GPG-verified auto-update timer (`narvi-auto-update.service`), not `just switch` or the CI cache-warmer.
To check a change, build it: `nix build .#nixosConfigurations.narvi.config.system.build.toplevel`.
