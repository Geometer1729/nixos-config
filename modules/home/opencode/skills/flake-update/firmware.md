# Firmware Review

Nothing installs BIOS or device firmware on these machines by itself:
`modules/nixos/fwupd.nix` only refreshes LVFS metadata, and LVFS lacks or lags
some vendor BIOSes (in December 2026 it offered gimli nothing while Dell was 23
releases ahead). So each flake update checks every host against its vendor.

## Policy

Flash a host's BIOS (or a device's firmware) when either holds:

- the newest vendor release fixes a security issue (a CVE or vendor advisory,
  Dell's "Urgent" or "Critical" criticality, ASUS or HP security notes);
- a newer release has been out for more than 3 months and is not installed.

Judge age by the vendor's newest release date, not `bios_date`: that is the
installed release's build date, and a board's last BIOS can be years old while
still being current (narvi's is from 2022).

## Steps

1. Read each host's firmware, without root:

   ```bash
   for host in durin gimli narvi; do
     echo "== $host"
     ssh -o BatchMode=yes -o ConnectTimeout=5 "$host" \
       'cat /sys/class/dmi/id/{sys_vendor,product_name,board_name,bios_version,bios_date}'
   done
   ```

   An unreachable host (gimli is a laptop and is often asleep) is recorded as
   unchecked, not a failure.
2. For each host, find the vendor's newest BIOS for that board on its support
   page (see Hosts), with its version, release date and whether it is a
   security fix. Vendor pages need a real browser (Dell rejects plain fetches):
   load the browse skill and use `tools.browse`.
3. Run `fwupdmgr get-updates` on each reachable host for the other devices
   (SSD, fingerprint reader, UEFI dbx). "No updates" there says nothing about
   the BIOS.
4. Apply the policy. For each update due, add a task for Brian (see the
   taskwarrior skill): `project:conf +next +@computer`, titled `Flash <host>
   BIOS <old> -> <new>` (or the device), with a note giving the release date,
   why it is due (security fix or age), the download link and checksum, and
   that host's install steps below. Flashing needs a reboot into firmware, so
   never start it yourself, and don't run `fwupdmgr update` either. First check
   for an existing pending task for the same host so a weekly run doesn't add
   duplicates.
5. Add a firmware table to the report: host, board, installed version, newest
   version and its date, security fix or not, and the decision (current, task
   added with its ID, or unchecked and why).

The review is complete when every host has a row.

## Hosts

### durin

ASUS ROG STRIX B450-F GAMING (Ryzen 9 3900X). Support page: ASUS's site for
that board, "Driver & Utility" → "BIOS & Firmware".

Last flash: 3003 → 6102 on 2026-12-06 with EZ Flash 3 from a USB stick (one
FAT32 partition), after checking the SHA-256 against ASUS's zip. A flash resets
BIOS settings to defaults; the `NixOS-boot` NVRAM entry survived, and
`modules/nixos/boot.nix` keeps a GRUB copy at `EFI/BOOT/BOOTX64.EFI` in case an
entry is lost. Read the release notes for anything about 3000-series CPU
support before going to a new AGESA.

### gimli

Dell XPS 15 9530. Support page: Dell's drivers page for the XPS 15 9530,
category "BIOS".

Last flash: 1.10.0 → 1.33.0 on 2026-12-08. Download Dell's `.exe`, check its
SHA-256 against Dell's, copy it to `/boot`, reboot, F12 → BIOS Flash Update and
pick the file. Afterwards delete it from `/boot` (the ESP is 500 MiB) and check
`/sys/class/dmi/id/bios_version`.

### narvi

HP EliteDesk 800 G3 DM 35W (board 829A), BIOS family P21. Support page: HP's
"Software and Drivers" for that model, category "BIOS".

Last flash: to P21 02.45 in early December 2026, by hand from a USB drive.
