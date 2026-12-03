import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync } from "node:fs"
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import test from "node:test"

import { branchName, create, GitError, isEnvFile, list, parseWorktrees, remove, type Tools } from "./git.ts"

test("a worktree's branch is its path below the project's directory", () => {
  const base = "/data/opencode/worktree"
  assert.equal(branchName("/data/opencode/worktree/d03f18/brian/brd-219-x", base), "brian/brd-219-x")
  assert.equal(branchName("/data/opencode/worktree/d03f18/quiet-falcon", base), "quiet-falcon")
  assert.equal(branchName("/elsewhere/tree", base), "tree", "an explicit directory")
  assert.equal(branchName("/data/opencode/worktree/d03f18", base), "d03f18")
})

test("only .env files are copied", () => {
  assert.equal(isEnvFile(".env"), true)
  assert.equal(isEnvFile("packages/glacial-wall/.env"), true)
  assert.equal(isEnvFile(".env.local"), false)
  assert.equal(isEnvFile("node_modules/"), false)
})

test("worktree list keeps checkouts, the main one first", () => {
  const porcelain = [
    "worktree /repo\nHEAD 1111\nbranch refs/heads/main",
    "worktree /trees/a\nHEAD 2222\ndetached",
    "worktree /trees/gone\nHEAD 3333\nbranch refs/heads/gone\nprunable gitdir file points to non-existent location",
    "",
  ].join("\n\n")
  assert.deepEqual(parseWorktrees(porcelain), [
    { directory: "/repo", type: "root" },
    { directory: "/trees/a", type: "worktree" },
  ])
  assert.deepEqual(parseWorktrees("worktree /bare.git\nbare\n\nworktree /trees/b\nHEAD 4444\n"), [
    { directory: "/trees/b", type: "worktree" },
  ])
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

test("worktrees get a fresh branch named after them, with .env files", async () => {
  const root = await mkdtemp(join(tmpdir(), "worktrees-"))
  process.env.XDG_DATA_HOME = join(root, "data")
  const trees = join(root, "data/opencode/worktree/abc123")
  const warnings: string[] = []
  const tools: Tools = { git: "git", warn: (message) => warnings.push(message) }
  const signal = AbortSignal.timeout(30_000)

  // origin has a PR branch and a main the clone hasn't fetched yet.
  const seed = join(root, "seed")
  await mkdir(seed)
  sh(seed, "init", "--quiet", "-b", "main")
  await writeFile(join(seed, ".gitignore"), ".env\n")
  sh(seed, "add", ".gitignore")
  sh(seed, "commit", "--quiet", "-m", "first")
  sh(seed, "branch", "feature/pr")
  sh(root, "clone", "--quiet", "--bare", seed, "origin.git")
  const repo = join(root, "repo")
  sh(root, "clone", "--quiet", join(root, "origin.git"), "repo")
  const stale = sh(repo, "rev-parse", "HEAD")
  sh(seed, "commit", "--quiet", "--allow-empty", "-m", "second")
  sh(seed, "push", "--quiet", join(root, "origin.git"), "main")
  const fresh = sh(seed, "rev-parse", "HEAD")
  await writeFile(join(repo, ".env"), "SECRET=1\n")
  await mkdir(join(repo, "packages/wall"), { recursive: true })
  await writeFile(join(repo, "packages/wall/.env"), "WALL=1\n")

  const ticket = join(trees, "brian/brd-1-thing")
  await mkdir(join(trees, "brian"), { recursive: true })
  assert.deepEqual(await create(tools, { sourceDirectory: repo, directory: ticket }, signal), { directory: ticket })
  assert.equal(sh(ticket, "symbolic-ref", "--short", "HEAD"), "brian/brd-1-thing")
  assert.equal(sh(ticket, "rev-parse", "HEAD"), fresh, "starts from origin, not the stale local main")
  assert.notEqual(fresh, stale)
  assert.throws(() => sh(ticket, "rev-parse", "--abbrev-ref", "@{upstream}"), "no upstream until pushed")
  assert.equal(await readFile(join(ticket, ".env"), "utf8"), "SECRET=1\n")
  assert.equal(await readFile(join(ticket, "packages/wall/.env"), "utf8"), "WALL=1\n")

  const pr = join(trees, "feature/pr")
  await create(tools, { sourceDirectory: repo, directory: pr }, signal)
  assert.equal(sh(pr, "rev-parse", "--abbrev-ref", "@{upstream}"), "origin/feature/pr")

  const pinned = join(trees, "pinned")
  await create(tools, { sourceDirectory: repo, directory: pinned, branch: stale }, signal)
  assert.equal(sh(pinned, "rev-parse", "HEAD"), stale, "an explicit starting ref wins")
  assert.equal(sh(pinned, "symbolic-ref", "--short", "HEAD"), "pinned")

  assert.deepEqual((await list(tools, repo, signal)).map((entry) => entry.type), ["root", "worktree", "worktree", "worktree"])

  await writeFile(join(pinned, "loose"), "x")
  await assert.rejects(remove(tools, { directory: pinned, force: false }, signal),
    (error) => error instanceof GitError && error.forceRequired)
  await remove(tools, { directory: pinned, force: true }, signal)
  assert.equal((await list(tools, repo, signal)).length, 3)

  await remove(tools, { directory: ticket, force: true }, signal)
  assert.equal(existsSync(join(trees, "brian")), false, "the name's empty parent goes too")
  assert.equal(existsSync(trees), true, "the project's directory stays")
  assert.deepEqual(warnings, [])
})
