# Encrypting Gimli on reinstall

`disk.encrypt` defaults to `false`. Turning it on changes the partition layout,
swap/resume device and initrd. **It does not encrypt an existing installation.**
Use the new layout only from an installer, after verifying the backup.

The target is a powered-off laptop: LUKS2 wraps the LVM volume group containing
both Btrfs and 4 GiB of swap. GRUB and the EFI partition remain unencrypted.
The YubiKey and a strong independent passphrase are alternative ways to unlock
the disk. Suspend keeps the disk unlocked; power down before travel.

## Before erasing anything

1. Have the laptop, AC power, YubiKey, encrypted external backup drive and
   [installer](../installer/README.md) ready. Test booting the installer in
   UEFI mode, networking and the keyboard layout. Check the key with
   `systemd-cryptenroll --fido2-device=list` and confirm FIDO2 `hmac-secret` support.
2. Save unpushed work and anything outside the persistence whitelist **before
   rebooting**. Check both users' homes, other subvolumes and `old_roots`.
   Stop writers and back up **all of `/persist`**, including other directories
   alongside `system`, with numeric owners, permissions, ACLs, xattrs and links
   intact. Keep an independently restorable disk image for rollback. Syncthing
   alone misses local state and keys.
3. Test a restore on separate storage. Check the SOPS key at
   `/persist/system/var/lib/sops-nix/key.txt` (root, `0400`), SSH host and user
   keys, machine ID, Tailscale state, Syncthing identity, both users' data and
   repos. Verify access to `nixos/sops-age/gimli` in `pass` from another machine.
   Keep recovery material available without this disk or this YubiKey.
4. Prepare a separate checkout **outside the target drive** with
   `disk.encrypt = true;` in `configurations/nixos/gimli/default.nix`. Build
   `.#nixosConfigurations.gimli.config.system.build.toplevel` and
   `.#nixosConfigurations.gimli.config.system.build.diskoScript` from that same
   checkout. Building is safe; running the script wipes the target. Do not
   switch the old installation to this checkout.

## Reinstall at the console

1. Disconnect the backup drive. Check `disk-report /dev/nvme0n1`, serial,
   capacity, and `lsblk -f` against the recorded target. Confirm the Disko
   `drive` matches. Stop if anything differs or the backup is unverified.
   Plan a drive-supported sanitize step with the owner before repartitioning:
   simply creating LUKS does not erase old plaintext in unused SSD blocks.
2. Run the prepared `diskoScript` as root from the installer. Enter the
   recovery passphrase privately at Disko's prompt. Never put it in Nix,
   arguments or logs. Verify `/mnt`, `/mnt/nix`, `/mnt/persist`, `/mnt/boot`
   and that both logical volumes are under `cryptroot` in `lsblk`.
3. Check that the partition label below resolves to the new LUKS2 partition.
   Enroll the YubiKey with PIN and touch, retaining the passphrase slot:

   ```sh
   dev=/dev/disk/by-partlabel/disk-main-root
   systemd-cryptenroll --fido2-device=auto --fido2-with-client-pin=yes --fido2-with-user-presence=yes "$dev"
   systemd-cryptenroll "$dev"
   cryptsetup open --test-passphrase --disable-external-tokens "$dev"
   ```

   Back up the LUKS header separately on protected storage after enrollment.
4. Reconnect the backup and restore the contents of `/persist` into the
   mounted `/mnt/persist` **before** installation. Recheck ownership and
   secrets. Run `nixos-install --flake .#gimli --no-root-passwd` from the
   prepared checkout. Root's password comes from SOPS.
5. Cold boot with the key, then without it using the passphrase. Test the
   authenticated rescue entry. Verify `lsblk -f`, `swapon --show`,
   `systemctl status rollback-root`, both homes, secrets, SSH, Tailscale and
   Syncthing across reboots. Keep the backup until these pass. Commit the
   enabled host setting before any routine deployment.

If installation or unlock fails, boot the installer and use the recovery
passphrase to open `cryptroot`, activate `root_vg` and inspect the subvolumes.
Do not rerun the formatting script to repair a boot failure.
