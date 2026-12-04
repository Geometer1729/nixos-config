---
name: Flake Update
description: Update flake inputs in an isolated worktree, analyze relevant upstream changes, test and deploy the configuration, and write the update report. Use explicitly for the full flake update workflow.
metadata:
  opencode/autoinvoke: false
---

# Flake Update

Update this repository's NixOS flake inputs and determine how upstream changes
affect the configuration. This workflow is still evolving. Report tool failures
and concrete limitations instead of silently weakening the checks.

## Worktree Contract

Never run an update in the primary `~/conf` worktree.

1. Read the current date with `date +%m-%d-%y`. Use branch
   `update-MM-DD-YY`.
2. Inspect `git worktree list --porcelain` and
   `git branch --list update-MM-DD-YY`.
3. Reuse the branch's registered worktree when it exists. Use the path reported
   by Git.
4. If the branch exists without a worktree, run:

   ```bash
   git worktree add /home/bbrian/Code/conf-update-MM-DD-YY update-MM-DD-YY
   ```

5. Otherwise, create the branch from the primary worktree's committed `HEAD`:

   ```bash
   git worktree add --no-track -b update-MM-DD-YY /home/bbrian/Code/conf-update-MM-DD-YY HEAD
   ```

For a new worktree, use `/home/bbrian/Code/conf-update-MM-DD-YY`. Use
`/tmp/flake-update/update-MM-DD-YY` for artifacts. Substitute the actual date
and any reused worktree path in every command.

After finding or creating the worktree:

- Run `direnv allow <worktree>` immediately after finding or creating it and
  before making any edits. The worktree starts from the already trusted
  committed `HEAD`; doing this up front avoids a blocked shell environment.
- Use it as `workdir` for every repository command.
- Pass its path explicitly to every `nh`, `nix`, and `nixos-rebuild` command.
  Do not rely on `NH_FLAKE`, which points at `~/conf`.
- Give every subagent the exact worktree and artifact paths. Never direct a
  subagent to use `~/conf`.
- Write all fixes and the report in the update worktree. Do not modify the
  primary worktree.
- Stage a newly created flake-relevant file before evaluation so Git-based
  flake discovery includes it. Do not stage unrelated files.

## 1. Update And Collect Evidence

Run:

```bash
flake-update --output-dir /tmp/flake-update/update-MM-DD-YY /home/bbrian/Code/conf-update-MM-DD-YY
```

The command repins the npm, GitLab-release and Docker pins (`flake-repin`), updates `flake.lock`, backs up the old lock file, fetches commit
details, prepares the stable nixpkgs range in `/home/bbrian/Code/nixpkgs`, and
performs an initial package-name filter. The parent reads only these summaries:

- changed input names, revisions, commit counts, and errors from
  `changelog.json`;
- `range_complete`, revisions, counts, and errors from
  `nixpkgs-changelog.json`;
- line counts for `all-nixpkgs-commits.txt`,
  `unmatched-nixpkgs-commits.txt`, and `nixpkgs-batches/`.

Raw commit lists, batches, package lists, and lock files are subagent evidence.
Do not read them into the parent context unless investigating a specific
reported candidate or an artifact consistency failure.

Confirm that the old lock file exists and that the changelog accounts for each
changed top-level input before continuing.

## 2. Analyze Every Input

For each changed non-nixpkgs input, use one parallel `explore` subagent. Each
prompt must include the exact worktree and artifact paths. Ask each subagent to:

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
Perform an exhaustive second scan.

1. Require `range_complete` in `nixpkgs-changelog.json` to be `true`. Stop and
   diagnose the script when it is false.
2. Spawn one parallel `explore` subagent for every generated batch. Do not
   sample or reduce the batch count. Give it the batch path, update worktree,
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
flake-repo-checkout owner/repo <old_rev> <new_rev> /tmp/flake-update/update-MM-DD-YY/repos/name
```

Then use its `old` and `new` detached worktrees. In all cases:

- never clone an upstream repository into the update worktree.

The unmatched scan is complete only when every unmatched commit belongs to a
reviewed batch and every candidate has a relevance decision.

## 4. Review Every Overlay

Use one `explore` subagent to review every file under `overlays/`, even when its
input did not change. Give it the update worktree, artifact directory, and
shared nixpkgs repository paths.

For each overlay:

- identify why it exists from its comments and overridden attributes;
- compare it with the updated nixpkgs or upstream package definition;
- decide whether to keep, refresh, or remove it;
- pay particular attention to version pins, temporary overrides, and
  compatibility patches.

When an overlay remains necessary, make sure its comments state the reason and,
when knowable, the condition for removal. Remove obsolete overlays and record
the evidence in the report. The subagent returns one concise decision with
evidence per overlay and no unrelated upstream details.

Then do the stale-pin review: check every source the update cannot move (see
"Pinning" in `AGENTS.md`) against its latest upstream release:

- each in-repo npm project (`git ls-files '*package-lock.json'`), with
  `npm outdated`;
- each container `image` not pinned by a flake-input digest
  (`rg 'image = ' -g '*.nix'`), comparing the deployed image with the registry;
- any flake input or hardcoded version pinned to a fixed tag.

Bump each stale pin, or record why it stays. The review is complete when every
such pin has a current, bumped, or kept-because decision in the report.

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

Build the exact update worktree:

```bash
nh os build /home/bbrian/Code/conf-update-MM-DD-YY --out-link /tmp/flake-update/update-MM-DD-YY/result
```

If the build fails, diagnose it against relevant upstream commits and apply
required fixes. Then run all mandatory validation:

```bash
just --justfile /home/bbrian/Code/conf-update-MM-DD-YY/justfile switch
nix flake check /home/bbrian/Code/conf-update-MM-DD-YY
nix develop /home/bbrian/Code/conf-update-MM-DD-YY -c health
```

`health` runs every local check (`systemd-health`, `disk-health`,
`syncthing-health`, `vim-health`, `gnome-health`) and then
`remote-builds-health`, and exits nonzero if any failed. Its output still
needs reconciling, since passing checks can print known warnings.

`just switch` must activate the update worktree on durin even when no
configuration fix was needed. It runs activation in a separate systemd unit, so
an OpenCode or sshd restart cannot kill it; never substitute `nh os switch` or
`nh os test`. When the update changes the `opencode` package, activation restarts the
OpenCode server (`modules/home/opencode/serve.sh`), which interrupts your own
`just switch` call and turn. Redirect its output to a file in the artifacts
directory. When you're resumed, read that file and the switch unit's journal
(`journalctl -u 'switch-*'`) instead of rerunning the switch. Load the `failures` skill to reconcile the build, evaluation,
activation, and local check results with this worktree's `failures.md` before
deciding whether checks pass.

Use `nix store diff-closures` and targeted queries for closure analysis. Record
raw store-path lists as artifacts when needed; do not read complete closure
listings into the parent context.

After local checks pass, run `just deploy switch narvi gimli` from the update
worktree. This deploys the update worktree directly to `narvi` and `gimli`;
`durin` already runs it from `just switch`. `deploy` exits 0 when a unit fails
during activation (it still sets the boot profile), so read its output for
`the following units failed` rather than relying on the exit status. Confirm
that Narvi activated the expected update-worktree system, then reboot it and
verify the running kernel and that `systemctl --failed` reports no failed units.
Activation never restarts `tailscaled` (see `modules/nixos/tailscale.nix`), so
deploys over Tailscale survive. If the update changed `tailscaled`, start the new
daemon on the hosts that were not rebooted: `sudo systemctl restart --no-block
tailscaled` on durin and `ssh gimli sudo systemctl restart --no-block tailscaled`
(the SSH session drops; the queued restart still runs).
Then check the deployed hosts. `health HOST` copies the worktree's checks to
each host and runs them against its activated system, then reruns
`remote-builds-health` once:

```bash
nix develop /home/bbrian/Code/conf-update-MM-DD-YY -c health gimli narvi
```

Do not run `just deploy` again on gimli. If Narvi or gimli is unavailable, ask
the user whether to wait or skip that host's deployment and checks. An explicit
skip counts as completion but must be recorded in the report.

Reconcile the remote results using the loaded `failures` skill before writing
the report.

## 7. Write The Report

Write the report to
`/home/bbrian/Code/conf-update-MM-DD-YY/update-reports/YYYY-MM-DD.md`. Follow the
format of existing reports and include:

- every command run and its result;
- every updated input and its commit count;
- all nixpkgs package changes affecting this configuration;
- relevant unmatched NixOS module, library, security, and infrastructure
  changes;
- the result for every local overlay: kept, updated, or removed;
- the stale-pin review decision for every pin;
- every breaking marker and whether it applies here;
- packages added to or removed from the closure;
- deployment and local and remote health-check results;
- the failure-baseline reconciliation summary;
- remaining risks, suggested manual tests, and follow-up work.

Run a general web search for reported breaking changes and targeted searches
for significant updates. Use the results to propose concrete checks for
behavior that automated tests may not cover.

## 8. Commit After Deployment

After deployment and all reachable checks finish:

1. Finalize the report with actual results.
2. Inspect `git status`, `git diff`, and recent `git log` in the update
   worktree.
3. Stage only the update's lock file, required fixes, failure-baseline changes,
   and report.
4. Commit them on the update branch with an update-specific message.

Wait for my go ahead to merge.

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
