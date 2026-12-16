# Every fleet machine's user key (fleet.nix), authorized on each of them.
map (host: host.userKey) (builtins.attrValues (import ./fleet.nix))
