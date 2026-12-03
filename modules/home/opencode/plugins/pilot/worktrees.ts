import { execFile } from "node:child_process"
import { rmdir, statfs } from "node:fs/promises"
import { readdirSync, statSync } from "node:fs"
import { dirname, isAbsolute, join, relative, sep } from "node:path"
import { promisify } from "node:util"

// The worktrees of the user's work repositories, and what keeps each one. A
// worktree can go when losing it costs nothing, so it can be recreated in a
// moment: no uncommitted or untracked files, a HEAD already on origin's default
// branch, and no unarchived session in it, nor an archived one a TUI still has
// open (prompting it would fail on the missing directory). The pilot archives
// finished sessions; once a worktree has none left, it prunes it here.

const run = promisify(execFile)

export interface Entry {
  directory: string
  head: string
  /** Absent when detached. */
  branch?: string
  /** The directory is gone; `git worktree prune` drops the entry. */
  missing: boolean
}

/** Linked worktrees from `git worktree list --porcelain`; the first block is the main checkout. */
export function parseLinked(porcelain: string): Entry[] {
  return porcelain.split("\n\n").slice(1).flatMap((block): Entry[] => {
    const lines = block.split("\n")
    const field = (name: string) => lines.find((line) => line.startsWith(`${name} `))?.slice(name.length + 1)
    const directory = field("worktree")
    if (!directory || lines.includes("bare")) return []
    const branch = field("branch")?.replace(/^refs\/heads\//, "")
    return [{
      directory,
      head: field("HEAD") ?? "",
      ...(branch ? { branch } : {}),
      missing: lines.some((line) => line.startsWith("prunable")),
    }]
  })
}

export const within = (directory: string, parent: string) => directory === parent || directory.startsWith(parent + sep)

export interface SessionFact {
  id: string
  title: string
  /** The pilot's status: approval, question, running, failed, finished (unread), interrupted, idle. */
  status: string
}

export interface Worktree extends Entry {
  repository: string
  /** `git status --porcelain` lines: uncommitted and untracked files (ignored ones don't count). */
  changes: string[]
  /** HEAD is on origin's default branch; undefined when that couldn't be checked. */
  merged?: boolean | undefined
  base?: string
  sessions: SessionFact[]
  /** IDs of the sessions in it that some TUI has open, archived or not; absent when that's unknown. */
  open?: string[]
  /** Inspecting it failed, so nothing is known about its files. */
  error?: string
}

/** Why a worktree must stay; none means it can be pruned. */
export function keeps(worktree: Worktree): string[] {
  if (worktree.missing) return []
  if (worktree.error) return [`could not inspect it: ${worktree.error}`]
  const reasons: string[] = []
  if (worktree.changes.length) reasons.push(`${worktree.changes.length} uncommitted or untracked files`)
  if (worktree.merged === false) reasons.push(`commits not on ${worktree.base}`)
  if (worktree.merged === undefined) reasons.push("could not compare with origin's default branch")
  if (worktree.sessions.length) reasons.push(`${worktree.sessions.length} unarchived sessions`)
  if (!worktree.open) reasons.push("could not tell which sessions a TUI has open")
  else {
    const archived = worktree.open.filter((id) => !worktree.sessions.some((session) => session.id === id))
    if (archived.length) reasons.push(`${archived.length} archived sessions still open in a TUI`)
  }
  return reasons
}

/** Sessions some TUI has open, from the notifications plugin; undefined when it isn't running. */
export function openSessions(): Set<string> | undefined {
  return (globalThis as { __confOpenCodeWaiting?: { open?: () => Set<string> } }).__confOpenCodeWaiting?.open?.()
}

export interface Places {
  git: string
  /** Main checkouts live directly in here (~/Code/work). */
  work: string
  /** OpenCode's worktree directory. */
  opencode: string
}

async function git(places: Places, cwd: string, args: string[], signal: AbortSignal): Promise<string> {
  try {
    const { stdout } = await run(places.git, args, { cwd, signal, maxBuffer: 64 << 20 })
    return stdout
  } catch (error) {
    const failure = error as { stderr?: string; message?: string; code?: unknown }
    throw Object.assign(new Error(failure.stderr?.trim() || failure.message || "git failed"), { code: failure.code })
  }
}

const exitCode = (error: unknown) => (error as { code?: unknown }).code

/** Main checkouts in the work directory: a linked worktree's .git is a file. */
function repositories(work: string): string[] {
  let names: string[]
  try {
    names = readdirSync(work)
  } catch {
    return []
  }
  return names.map((name) => join(work, name)).filter((path) => {
    try {
      return statSync(join(path, ".git")).isDirectory()
    } catch {
      return false
    }
  })
}

/** Facts about one worktree, without its sessions. */
async function inspect(places: Places, repository: string, entry: Entry, base: string | undefined, signal: AbortSignal): Promise<Worktree> {
  const worktree: Worktree = { ...entry, repository, changes: [], sessions: [], ...(base ? { base } : {}) }
  if (entry.missing) return worktree
  try {
    worktree.changes = (await git(places, entry.directory, ["status", "--porcelain"], signal)).split("\n").filter(Boolean)
  } catch (error) {
    return { ...worktree, error: (error as Error).message }
  }
  if (base) {
    worktree.merged = await git(places, repository, ["merge-base", "--is-ancestor", entry.head, base], signal)
      .then(() => true, (error: unknown) => exitCode(error) === 1 ? false : undefined)
  }
  return worktree
}

/**
 * Linked worktrees of the work repositories that OpenCode made, or the older
 * ~/Code/work/wts ones, after fetching origin so "merged" is current. Ones made
 * by hand elsewhere are left out.
 */
export async function listWorktrees(places: Places, signal: AbortSignal): Promise<{ worktrees: Worktree[]; warnings: string[] }> {
  const warnings: string[] = []
  const managed = (directory: string) => within(directory, places.opencode) || within(directory, join(places.work, "wts"))
  const perRepository = await Promise.all(repositories(places.work).map(async (repository) => {
    const entries = parseLinked(await git(places, repository, ["worktree", "list", "--porcelain"], signal))
      .filter((entry) => managed(entry.directory))
    if (!entries.length) return []
    await git(places, repository, ["fetch", "--quiet", "origin"], signal)
      .catch((error: Error) => warnings.push(`${repository}: fetching origin failed, using the last fetched state: ${error.message}`))
    let base: string | undefined
    for (const candidate of ["origin/HEAD", "origin/main", "origin/master"]) {
      if (await git(places, repository, ["rev-parse", "--verify", "--quiet", `refs/remotes/${candidate}`], signal).then(() => true, () => false)) {
        base = candidate
        break
      }
    }
    return Promise.all(entries.map((entry) => inspect(places, repository, entry, base, signal)))
  }))
  return { worktrees: perRepository.flat(), warnings }
}

/** Removes a worktree nothing keeps, then its branch (its commits are on origin's default branch). */
export async function prune(places: Places, worktree: Worktree, signal: AbortSignal): Promise<{ branchDeleted: boolean }> {
  if (keeps(worktree).length) throw new Error(`${worktree.directory} must stay: ${keeps(worktree).join("; ")}`)
  if (worktree.missing) {
    await git(places, worktree.repository, ["worktree", "prune"], signal)
  } else {
    await git(places, worktree.repository, ["worktree", "remove", worktree.directory], signal)
    await removeEmptyParents(worktree.directory, places.opencode)
  }
  if (!worktree.branch) return { branchDeleted: false }
  // Only the commit checked just now is known to be on origin.
  const tip = await git(places, worktree.repository, ["rev-parse", "--verify", "--quiet", `refs/heads/${worktree.branch}`], signal)
    .then((output) => output.trim(), () => undefined)
  if (tip !== worktree.head) return { branchDeleted: false }
  return git(places, worktree.repository, ["branch", "-D", worktree.branch], signal)
    .then(() => ({ branchDeleted: true }), () => ({ branchDeleted: false }))
}

/** A branch name with slashes (brian/brd-1) leaves brian/ behind in OpenCode's worktree directory. */
async function removeEmptyParents(directory: string, base: string): Promise<void> {
  if (!within(directory, base)) return
  // Stop at the project's directory, the first level below the base.
  for (let parent = dirname(directory); ; parent = dirname(parent)) {
    const path = relative(base, parent)
    if (!path || path.startsWith("..") || isAbsolute(path) || path.split(sep).length < 2) return
    try {
      await rmdir(parent)
    } catch {
      return
    }
  }
}

export async function freeBytes(directory: string): Promise<number> {
  const stats = await statfs(directory)
  return stats.bavail * stats.bsize
}
