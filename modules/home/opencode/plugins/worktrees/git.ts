import { execFile } from "node:child_process"
import { copyFile, mkdir, rmdir } from "node:fs/promises"
import { homedir } from "node:os"
import { basename, dirname, isAbsolute, join, relative, sep } from "node:path"
import { promisify } from "node:util"

const run = promisify(execFile)

export interface Tools {
  git: string
  /** Allows the new worktree's .envrc files; without it they stay blocked. */
  direnv?: string
  /** Problems that leave a usable worktree behind, such as a failed fetch. */
  warn: (message: string) => void
}

export class GitError extends Error {
  readonly forceRequired: boolean
  constructor(message: string, forceRequired = false) {
    super(message)
    this.forceRequired = forceRequired
  }
}

async function git(tools: Tools, cwd: string, args: string[], signal: AbortSignal): Promise<string> {
  try {
    const { stdout } = await run(tools.git, args, { cwd, signal, maxBuffer: 64 * 1024 * 1024 })
    return stdout
  } catch (error) {
    const failure = error as { stderr?: string; message?: string }
    const message = failure.stderr?.trim() || failure.message || "git failed"
    throw new GitError(message, /contains modified or untracked files|is dirty/i.test(message))
  }
}

const succeeds = (tools: Tools, cwd: string, args: string[], signal: AbortSignal) =>
  git(tools, cwd, args, signal).then(() => true, () => false)

const nulSeparated = (output: string) => output.split("\0").filter(Boolean)

/** OpenCode's default worktree parent: <data>/opencode/worktree/<first six project ID characters>. */
export function worktreeBase(env = process.env): string {
  return join(env.XDG_DATA_HOME || join(homedir(), ".local/share"), "opencode", "worktree")
}

/**
 * The branch a worktree is for: the name OpenCode placed it under, which is
 * its path below the project's directory in the worktree base, slashes and all
 * (brian/brd-219-… for a worktree created with that name). A directory elsewhere
 * (an explicit `directory`) is named after its last component.
 */
export function branchName(directory: string, base = worktreeBase()): string {
  const path = relative(base, directory)
  const parts = path.split(sep)
  if (path.startsWith("..") || isAbsolute(path) || parts.length < 2) return basename(directory)
  return parts.slice(1).join("/")
}

export interface CreateInput {
  sourceDirectory: string
  directory: string
  /** The starting ref, not a branch name. */
  branch?: string
}

/**
 * Adds a worktree on a branch named after it, unlike Git's built-in strategy,
 * which detaches at the source checkout's HEAD (often a stale local main):
 * - an existing local branch of that name is checked out;
 * - else one on origin is checked out tracking it (a PR's branch);
 * - else it is created from `branch`, or origin's default branch after a
 *   fetch, without an upstream.
 * Then it brings over what a fresh checkout lacks: the ignored .env files and
 * direnv approval for the .envrc files approved in the source checkout.
 */
export async function create(tools: Tools, input: CreateInput, signal: AbortSignal): Promise<{ directory: string }> {
  const source = input.sourceDirectory
  const directory = input.directory
  const name = branchName(directory)
  const origin = await succeeds(tools, source, ["remote", "get-url", "origin"], signal)
  if (origin) {
    await git(tools, source, ["fetch", "--quiet", "origin"], signal)
      .catch((error: Error) => tools.warn(`Fetching origin failed, starting from the last fetched state: ${error.message}`))
  }
  const ref = (name: string) => succeeds(tools, source, ["rev-parse", "--verify", "--quiet", name], signal)
  const start = input.branch ?? (origin && await ref("refs/remotes/origin/HEAD") ? "origin/HEAD" : "HEAD")

  let args: string[]
  if (!await succeeds(tools, source, ["check-ref-format", "--branch", name], signal)) {
    tools.warn(`"${name}" is not a valid branch name; the worktree is detached at ${start}.`)
    args = ["--detach", "--", directory, start]
  } else if (input.branch === undefined && await ref(`refs/heads/${name}`)) {
    args = ["--", directory, name]
  } else if (input.branch === undefined && origin && await ref(`refs/remotes/origin/${name}`)) {
    args = ["--track", "-b", name, "--", directory, `origin/${name}`]
  } else {
    args = ["--no-track", "-b", name, "--", directory, start]
  }
  await git(tools, source, ["worktree", "add", "--quiet", ...args], signal)

  await copyEnvFiles(tools, source, directory, signal)
    .catch((error: Error) => tools.warn(`Copying .env files failed: ${error.message}`))
  if (tools.direnv) {
    await allowEnvrcs(tools, tools.direnv, source, directory, signal)
      .catch((error: Error) => tools.warn(`Allowing .envrc files failed: ${error.message}`))
  }
  return { directory }
}

export const isEnvFile = (path: string) => path === ".env" || path.endsWith("/.env")

/** Ignored .env files, at the root or in packages, don't come with a worktree. */
async function copyEnvFiles(tools: Tools, source: string, directory: string, signal: AbortSignal): Promise<void> {
  // --directory lists ignored directories like node_modules without descending.
  const ignored = nulSeparated(await git(tools, source,
    ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], signal))
  for (const file of ignored.filter(isEnvFile)) {
    await mkdir(dirname(join(directory, file)), { recursive: true })
    await copyFile(join(source, file), join(directory, file))
  }
}

/** The worktree's .envrc files whose counterpart in the source checkout is allowed. */
async function allowEnvrcs(tools: Tools, direnv: string, source: string, directory: string, signal: AbortSignal): Promise<void> {
  const envrcs = nulSeparated(await git(tools, directory, ["ls-files", "-z"], signal))
    .filter((path) => path === ".envrc" || path.endsWith("/.envrc"))
  for (const envrc of envrcs) {
    const original = join(source, envrc)
    const status = await run(direnv, ["status", "--json"], { cwd: dirname(original), signal })
      .then(({ stdout }) => JSON.parse(stdout) as { state?: { foundRC?: { path?: string; allowed?: number } | null } })
      .catch(() => undefined)
    // 0 is direnv's Allowed; NotAllowed and Denied stay blocked in the worktree too.
    const found = status?.state?.foundRC
    if (found?.path !== original || found.allowed !== 0) continue
    await run(direnv, ["allow", join(directory, envrc)], { signal })
  }
}

export async function remove(tools: Tools, input: { directory: string; force: boolean }, signal: AbortSignal): Promise<void> {
  const common = (await git(tools, input.directory,
    ["rev-parse", "--path-format=absolute", "--git-common-dir"], signal)).trim()
  await git(tools, dirname(common),
    ["--git-dir", common, "worktree", "remove", ...(input.force ? ["--force"] : []), input.directory], signal)
  await removeEmptyParents(input.directory)
}

/** A name with slashes leaves directories (brian/ of brian/brd-1) once its worktree is gone. */
async function removeEmptyParents(directory: string, base = worktreeBase()): Promise<void> {
  // Stop at the project's directory, the first level below the base.
  for (let parent = dirname(directory); relative(base, parent).split(sep).length > 1; parent = dirname(parent)) {
    if (relative(base, parent).startsWith("..") || isAbsolute(relative(base, parent))) return
    try {
      await rmdir(parent)
    } catch {
      return
    }
  }
}

export interface Entry {
  directory: string
  type: "root" | "worktree"
}

/** `git worktree list --porcelain`: the main checkout first, then linked worktrees. */
export function parseWorktrees(porcelain: string): Entry[] {
  return porcelain.split("\n\n").flatMap((block, index): Entry[] => {
    const lines = block.split("\n")
    const directory = lines.find((line) => line.startsWith("worktree "))?.slice("worktree ".length)
    // A bare repository has no checkout; a prunable worktree's directory is gone.
    if (!directory || lines.includes("bare") || lines.some((line) => line.startsWith("prunable"))) return []
    return [{ directory, type: index === 0 ? "root" : "worktree" }]
  })
}

export async function list(tools: Tools, sourceDirectory: string, signal: AbortSignal): Promise<Entry[]> {
  return parseWorktrees(await git(tools, sourceDirectory, ["worktree", "list", "--porcelain"], signal))
}
