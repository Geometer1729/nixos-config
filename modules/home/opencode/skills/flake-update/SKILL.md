---
name: Flake Update
description: Update flake inputs in ~/conf, analyze relevant upstream changes, test and deploy the configuration, and write the update report. Use explicitly for the full flake update workflow.
metadata:
  opencode/autoinvoke: false
---

# Flake Update

Update this repository's NixOS flake inputs and determine how upstream changes
affect the configuration. This workflow is still evolving. Report tool failures
and concrete limitations instead of silently weakening the checks.

## Checkout And Artifacts

The update runs in the shared `~/conf` checkout on `master`. The pilot's conf
lane gives this session the checkout to itself, so there is no update branch
or worktree.

1. Check that `git status` in `~/conf` is clean and the branch is `master`. If
   not, stop and ask: uncommitted work there belongs to someone else.
2. Delete past runs' artifacts: `rm -rf /home/bbrian/Code/flake-update-artifacts`.
3. Read the date with `date +%m-%d-%y`. This run's artifact directory is
   `/home/bbrian/Code/flake-update-artifacts/update-MM-DD-YY`, persisted so a
   reboot mid-update keeps it. Substitute the actual date in every command.
4. Check whether a NixOS release bump is due:
   `nix eval .#nixosConfigurations.durin.config.warnings --json`. If it says to
   move every release ref (`modules/nixos/base.nix`), move them in `flake.nix`
   now, before step 1 (see Release Bump).

Use `~/conf` as `workdir` for every repository command, and give every
subagent the artifact directory. Stage a newly created flake-relevant file
before evaluation so Git-based flake discovery includes it.

## 1. Update And Collect Evidence

Run:

```bash
flake-update --output-dir /home/bbrian/Code/flake-update-artifacts/update-MM-DD-YY
```

The command repins the npm, GitLab-release and Docker pins (`flake-repin`), updates `flake.lock`, backs up the old lock file, fetches commit
details, prepares the stable nixpkgs range in `/home/bbrian/Code/nixpkgs`, and
performs an initial package-name filter. The parent reads only these summaries:

- changed input names, revisions, commit counts, and errors from
  `changelog.json`;
- `ref-changes.json`;
- `range_complete` (or `release_bump`), revisions, counts, and errors from
  `nixpkgs-changelog.json`;
- line counts for `all-nixpkgs-commits.txt`,
  `unmatched-nixpkgs-commits.txt`, and `nixpkgs-batches/`.

Raw commit lists, batches, package lists, and lock files are subagent evidence.
Do not read them into the parent context unless investigating a specific
reported candidate or an artifact consistency failure.

Confirm that the old lock file exists and that the changelog accounts for each
changed top-level input before continuing.

### Release Bump

`ref-changes.json` lists inputs whose branch moved (`nixos-26.05` ->
`nixos-26.11`). A NixOS release bump moves nixpkgs, home-manager, nixvim and
stylix together; when the flake moves one, move the others to the same
release. For a nixpkgs release bump,
`nixpkgs-changelog.json` has `release_bump` and `release_notes` instead of a
commit range: there are no batches, and steps 2 and 3 change as follows.

- Give each release note in `release_notes` (NixOS and nixpkgs) to its own
  `explore` subagent instead of the package-matched and unmatched scans. It
  checks every backward-incompatible change, removal and rename against the
  configuration and returns only those that apply.
- For each other input in `ref-changes.json`, its subagent reads that
  release's notes (home-manager: `docs/release-notes/rl-XXXX.md` and
  `modules/misc/news/`) rather than the capped commit list.
- Hacks waiting on the new release are found by step 4. Also grep for
  unmarked comments waiting on it (`rg '26\.11'` for 26.11), resolve each
  workaround they describe, and mark any that stays.
- Leave every `stateVersion` alone.
- Treat evaluation warnings from the step 6 build as findings: renamed and
  removed options surface there.

The release bump is analyzed when every release note has a subagent result
and every waiting comment and evaluation warning has a decision.

## 2. Analyze Every Input

For each changed non-nixpkgs input, use one parallel `explore` subagent. Each
prompt must include the artifact path. Ask each subagent to:

- find how the input is used in this configuration;
- inspect its commits and release notes;
- identify changes to features or options used here;
- flag breaking changes, deprecations, removals, migrations, and renames;
- return only applicable findings with evidence and a relevance assessment;
- use at most 10 concise bullets, or one line when no relevant change exists.

Escalate a specific finding to a `general` subagent only when it requires a
complicated migration analysis or remains ambiguous after targeted inspection.
Do not repeat the entire input analysis during escalation.

Use a separate `explore` subagent for the package-matched nixpkgs commits. It
reads `nixpkgs-changelog.json`, linked pull request descriptions, and migration
notes. It must investigate every entry marked `"package": "BREAKING"` instead
of assuming the marker affects this configuration, and return only applicable
findings in at most 10 concise bullets.

## 3. Scan Unmatched Nixpkgs Commits

The package-name filter misses NixOS modules, `lib`, and infrastructure changes.
Perform an exhaustive second scan. A nixpkgs release bump has no commit range
and skips this step (see Release Bump).

1. Require `range_complete` in `nixpkgs-changelog.json` to be `true`. Stop and
   diagnose the script when it is false.
2. Spawn one parallel `explore` subagent for every generated batch. Do not
   sample or reduce the batch count. Give it the batch path,
   artifact directory, and `/home/bbrian/Code/nixpkgs` as the source repository.
3. Each subagent classifies every commit subject in its batch against the
   actual NixOS, Home Manager, and Nixvim configuration. It uses the source
   repository only to inspect plausible candidates, with that path as the
   shell tool's `workdir` so existing read-only Git permissions apply.
4. Each subagent confirms the number of classified commits, then returns only
   potentially relevant module, service, library, security, evaluation, and
   build-infrastructure candidates. Limit the response to 10 concise candidate
   bullets plus the coverage confirmation. Do not return rejected commits.
5. Escalate only ambiguous candidates to `general` subagents. Investigate every
   candidate and include every relevant result in the report.

When source trees for non-nixpkgs upstream repositories are needed, run:

```bash
flake-repo-checkout owner/repo <old_rev> <new_rev> /home/bbrian/Code/flake-update-artifacts/update-MM-DD-YY/repos/name
```

Then use its `old` and `new` detached worktrees. Clone upstream repositories
only under the artifact directory, never into `~/conf`.

The unmatched scan is complete only when every unmatched commit belongs to a
reviewed batch and every candidate has a relevance decision.

## 4. Review Every Hack

Every workaround in the configuration is marked with a `HACK:` comment that
names its upstream issue and a `Remove when:` condition (see "Hacks" in
`AGENTS.md`). After the update, find the ones that can go:

1. List them, with the upstream issue and PR states:

   ```bash
   hacks --json > /home/bbrian/Code/flake-update-artifacts/update-MM-DD-YY/hacks.json
   ```

   It exits 1 and names any marker without `Remove when:`; fix those markers.
2. Collect the removal warnings from every host's updated configuration:

   ```bash
   for host in durin gimli narvi; do
     nix eval ".#nixosConfigurations.$host.config.warnings" --json
   done
   ```

   Warnings that `lib.warnIf` raises in overlays print to stderr during
   evaluation instead; read them from the step 6 build output too.
3. Split the hacks into batches of about 10 and give each batch to an `explore`
   subagent with the artifact directory, the shared nixpkgs repository path
   and the warnings. For each hack it reads the marker and the code, checks
   the `Remove when:` condition against the updated inputs (package versions
   in the new lock, the upstream issue or PR state from `hacks.json`, whether
   a fix is released and packaged) and returns one line: remove (with
   evidence), keep (why the condition still fails), or refresh (the hack or
   its marker needs updating, e.g. an issue closed without a fix).
4. Also review every file under `overlays/` the same way, even an overlay
   without a marker, and mark any that lacks one.

Remove every hack whose condition holds, or record in the report why it
stays despite a firing warning. The review is complete when every hack and
every warning has a decision in the report.

Then do the stale-pin review: check every source the update cannot move (see
"Pinning" in `AGENTS.md`) against its latest upstream release:

- each in-repo npm project (`git ls-files '*package-lock.json'`), with
  `npm outdated`;
- each container `image` not pinned by a flake-input digest
  (`rg 'image = ' -g '*.nix'`), comparing the deployed image with the registry;
- any flake input or hardcoded version pinned to a fixed tag.

Bump each stale pin, or record why it stays. The review is complete when every
such pin has a current, bumped, or kept-because decision in the report.

Then review firmware: follow `firmware.md` in this skill's directory. It
checks each host's BIOS and device firmware against the vendor's newest release
and adds a task for Brian when a security fix or a release older than 3 months
is not installed.

## 5. Assess Relevance And Required Fixes

Organize findings into:

1. no action needed;
2. worth reviewing;
3. action required.

Include both package-matched and unmatched nixpkgs findings. Search the actual
configuration before claiming a deprecated option or breaking package change
applies. Use upstream documentation and targeted web searches for significant
version changes or unclear migration notes.

Apply the smallest configuration fixes required by the update. Explain any
uncertainty that cannot be resolved from the repository or upstream evidence.

## 6. Build, Activate, And Check

Build:

```bash
nh os build --out-link /home/bbrian/Code/flake-update-artifacts/update-MM-DD-YY/result
```

If the build fails, diagnose it against relevant upstream commits and apply
required fixes. Then run all mandatory validation:

```bash
just switch
nix flake check
nix develop -c health
```

`health` runs every local check (`systemd-health`, `disk-health`,
`syncthing-health`, `vim-health`, `gnome-health`) and then
`remote-builds-health`, and exits nonzero if any failed. Its output still
needs reconciling, since passing checks can print known warnings.

`just switch` must activate the update on durin even when no configuration
fix was needed. It runs activation in a separate systemd unit, so
an OpenCode or sshd restart cannot kill it; never substitute `nh os switch` or
`nh os test`. When the update changes the `opencode` package, activation restarts the
OpenCode server (`modules/home/opencode/serve.sh`), which interrupts your own
`just switch` call and turn. Redirect its output to a file in the artifacts
directory. When you're resumed, read that file and the switch unit's journal
(`journalctl -u 'switch-*'`) instead of rerunning the switch. Load the `failures` skill to reconcile the build, evaluation,
activation, and local check results with `failures.md` before
deciding whether checks pass.

Use `nix store diff-closures` and targeted queries for closure analysis. Record
raw store-path lists as artifacts when needed; do not read complete closure
listings into the parent context.

After local checks pass, run `just deploy switch narvi gimli`. `durin` already
runs the update from `just switch`.
<!-- HACK: deploy exits 0 on a failed unit because it passes nh
--continue-on-activation-failure (nh sets the boot profile only after
activation succeeds); see modules/home/system/deploy.sh.
Remove when: deploy.sh no longer passes --continue-on-activation-failure. -->
`deploy` exits 0 when a unit fails
during activation (it still sets the boot profile), so read its output for
`the following units failed` rather than relying on the exit status. Confirm
that Narvi activated the expected system, then reboot it and
verify the running kernel and that `systemctl --failed` reports no failed units.
Remote activation runs in a detached unit (nh's `systemd-run`, systemd >= 261),
so it finishes even when restarting `tailscaled` drops the SSH session. If nh
then reports that the bootloader step failed, run `just deploy boot HOST`.
Then check the deployed hosts. `health HOST` copies the checkout's checks to
each host and runs them against its activated system, then reruns
`remote-builds-health` once:

```bash
nix develop -c health gimli narvi
```

Do not run `just deploy` again on gimli. If Narvi or gimli is unavailable, ask
the user whether to wait or skip that host's deployment and checks. An explicit
skip counts as completion but must be recorded in the report.

Reconcile the remote results using the loaded `failures` skill before writing
the report.

## 7. Write The Report

Write the report to `~/conf/update-reports/YYYY-MM-DD.md`. Follow the format of
existing reports, except that older reports cite artifact files: the artifacts
are deleted at the end, so put any evidence the report relies on in the report
itself. Include:

- every command run and its result;
- every updated input and its commit count;
- all nixpkgs package changes affecting this configuration;
- relevant unmatched NixOS module, library, security, and infrastructure
  changes;
- the decision for every hack and overlay: kept, refreshed, or removed;
- the stale-pin review decision for every pin;
- the firmware table, with any flash tasks added;
- every breaking marker and whether it applies here;
- packages added to or removed from the closure;
- deployment and local and remote health-check results;
- the failure-baseline reconciliation summary;
- remaining risks, suggested manual tests, and follow-up work.

Run a general web search for reported breaking changes and targeted searches
for significant updates. Use the results to propose concrete checks for
behavior that automated tests may not cover.

## 8. Commit, Push And Clean Up

After deployment and all reachable checks finish:

1. Finalize the report with actual results.
2. Inspect `git status`, `git diff`, and recent `git log`.
3. Stage only the update's lock file, required fixes, failure-baseline changes,
   and report.
4. Commit them on `master` with an update-specific message and push.
5. Delete this run's artifacts: `rm -rf /home/bbrian/Code/flake-update-artifacts`.

Done when the commit is on `origin/master` and the artifact directory is gone.

## Command Reference

```text
flake-update [--dry-run] [--no-fetch] [--output-dir dir] [flake-path]
```

- `--dry-run`: analyze the current lock file against the previous commit
  without updating it.
- `--no-fetch`: skip GitHub and GitLab commit fetching.
- `--output-dir`: choose the artifact directory.

To analyze a nixpkgs range separately:

```bash
nixpkgs-changelog <old-rev> <new-rev> [--json]
```

If API rate limiting produces partial data, retain the artifacts and retry or
use a local checkout. If package extraction falls back to grep, inspect
`config-packages.txt` and state that package matching may be incomplete.
