import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync } from "node:fs"
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"

import { keeps, listWorktrees, parseLinked, prune, type Worktree } from "./worktrees.ts"

test("only linked worktrees are listed, missing ones marked", () => {
  assert.deepEqual(parseLinked([
    "worktree /repo\nHEAD 1111\nbranch refs/heads/main",
    "worktree /trees/a\nHEAD 2222\ndetached",
    "worktree /trees/b\nHEAD 3333\nbranch refs/heads/brian/b\nprunable gitdir file points to non-existent location",
    "",
  ].join("\n\n")), [
    { directory: "/trees/a", head: "2222", missing: false },
    { directory: "/trees/b", head: "3333", branch: "brian/b", missing: true },
  ])
})

test("a worktree stays for changes, unmerged commits or sessions", () => {
  const clean: Worktree = {
    directory: "/t", head: "1", missing: false, repository: "/r", changes: [], merged: true, base: "origin/HEAD", sessions: [], open: [],
  }
  assert.deepEqual(keeps(clean), [])
  assert.deepEqual(keeps({ ...clean, changes: ["?? x"], merged: false, sessions: [{ id: "s", title: "t", status: "idle" }] }), [
    "1 uncommitted or untracked files", "commits not on origin/HEAD", "1 unarchived sessions",
  ])
  const { open: _, ...unknown } = clean
  assert.deepEqual(keeps(unknown), ["could not tell which sessions a TUI has open"])
  assert.deepEqual(keeps({ ...clean, open: ["a"] }), ["1 archived sessions still open in a TUI"])
  assert.deepEqual(keeps({ ...clean, open: ["s"], sessions: [{ id: "s", title: "t", status: "idle" }] }), ["1 unarchived sessions"],
    "an unarchived open session counts once")
  assert.deepEqual(keeps({ ...clean, merged: undefined }), ["could not compare with origin's default branch"])
  assert.deepEqual(keeps({ ...clean, error: "boom" }), ["could not inspect it: boom"])
  assert.deepEqual(keeps({ ...clean, missing: true, merged: undefined }), [], "a missing directory only needs its entry pruned")
})

const environment = {
  ...process.env,
  GIT_CONFIG_NOSYSTEM: "1",
  GIT_CONFIG_GLOBAL: "/dev/null",
  GIT_AUTHOR_NAME: "test",
  GIT_AUTHOR_EMAIL: "test@example.com",
  GIT_COMMITTER_NAME: "test",
  GIT_COMMITTER_EMAIL: "test@example.com",
}
Object.assign(process.env, environment)
const sh = (cwd: string, ...args: string[]) =>
  execFileSync("git", args, { cwd, env: environment, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim()

test("worktrees on origin's default branch are pruned with their branch; the rest stay", async () => {
  const root = await mkdtemp(join(tmpdir(), "pilot-worktrees-"))
  const places = { git: "git", work: join(root, "work"), opencode: join(root, "data/opencode/worktree") }
  const signal = AbortSignal.timeout(30_000)

  const seed = join(root, "seed")
  await mkdir(seed)
  sh(seed, "init", "--quiet", "-b", "main")
  sh(seed, "commit", "--quiet", "--allow-empty", "-m", "first")
  sh(root, "clone", "--quiet", "--bare", seed, "origin.git")
  await mkdir(places.work)
  const repo = join(places.work, "repo")
  sh(places.work, "clone", "--quiet", join(root, "origin.git"), "repo")
  const tree = (name: string) => name.startsWith("wts/") ? join(places.work, name) : join(places.opencode, "abc123", name)

  sh(repo, "worktree", "add", "--quiet", "-b", "brian/merged", tree("brian/merged"))
  sh(repo, "worktree", "add", "--quiet", "-b", "dirty", tree("wts/dirty"))
  await writeFile(join(tree("wts/dirty"), "loose"), "x")
  sh(repo, "worktree", "add", "--quiet", "-b", "ahead", tree("wts/ahead"))
  sh(tree("wts/ahead"), "commit", "--quiet", "--allow-empty", "-m", "unpushed")
  sh(repo, "worktree", "add", "--quiet", "--detach", tree("wts/gone"))
  await rm(tree("wts/gone"), { recursive: true })
  sh(repo, "worktree", "add", "--quiet", "--detach", join(root, "by-hand"))
  // Merged after the worktree was made: origin moved on past its HEAD.
  sh(seed, "commit", "--quiet", "--allow-empty", "-m", "second")
  sh(seed, "push", "--quiet", join(root, "origin.git"), "main")

  const { worktrees, warnings } = await listWorktrees(places, signal)
  assert.deepEqual(warnings, [])
  for (const worktree of worktrees) worktree.open = []
  const byName = new Map(worktrees.map((worktree) => [worktree.directory.split("/").pop(), worktree]))
  assert.deepEqual([...byName.keys()].sort(), ["ahead", "dirty", "gone", "merged"], "hand-made worktrees elsewhere are left out")
  assert.deepEqual(keeps(byName.get("merged")!), [])
  assert.deepEqual(keeps(byName.get("gone")!), [])
  assert.deepEqual(keeps(byName.get("dirty")!), ["1 uncommitted or untracked files"])
  assert.deepEqual(keeps(byName.get("ahead")!), ["commits not on origin/HEAD"])
  await assert.rejects(prune(places, byName.get("ahead")!, signal), /must stay/)

  assert.deepEqual(await prune(places, byName.get("merged")!, signal), { branchDeleted: true })
  assert.equal(existsSync(tree("brian/merged")), false)
  assert.equal(existsSync(join(places.opencode, "abc123/brian")), false, "the name's empty parent goes too")
  assert.equal(existsSync(join(places.opencode, "abc123")), true, "the project's directory stays")
  assert.equal(sh(repo, "branch", "--list", "brian/merged"), "")

  assert.deepEqual(await prune(places, byName.get("gone")!, signal), { branchDeleted: false })
  const left = (await listWorktrees(places, signal)).worktrees.map((worktree) => worktree.directory.split("/").pop()).sort()
  assert.deepEqual(left, ["ahead", "dirty"])
})
