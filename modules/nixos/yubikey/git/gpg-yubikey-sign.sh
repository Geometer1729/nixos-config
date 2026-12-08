#!/usr/bin/env bash
# HACK: given the primary key, gpg signs with its newest signing subkey even when that
# subkey's YubiKey isn't the one plugged in, so swap in the inserted card's own key.
# Remove when: `gpg -bsau <primary key>` signs with whichever YubiKey's subkey is
# inserted, for both the primary and backup keys (gnupg 2.4.9 now).
#
# git's gpg.program: git calls `gpg --status-fd=2 -bsau <user.signingkey>`.

args=("$@")

for i in "${!args[@]}"; do
  if [[ ${args[i]} == -bsau ]]; then
    card_key=$(gpg --card-status --with-colons 2>/dev/null | awk -F: '$1 == "fpr" { print $2 }') || true
    if [[ -n ${card_key:-} ]]; then
      args[i + 1]="$card_key!"
    fi
  fi
done

exec gpg "${args[@]}"
