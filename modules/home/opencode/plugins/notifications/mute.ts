import { readFile } from "node:fs/promises"
import { isAbsolute, join, relative } from "node:path"

// Written by `notification-center work`: the epoch second when work sessions unmute.
export function muteFile(): string {
  if (!process.env.XDG_RUNTIME_DIR) throw new Error("XDG_RUNTIME_DIR is required for the work mute")
  return join(process.env.XDG_RUNTIME_DIR, "work-muted-until")
}

export async function mutedUntil(path: string, now = Date.now()): Promise<number | undefined> {
  const until = Number((await readFile(path, "utf8").catch(() => "")).trim()) * 1000
  return Number.isFinite(until) && until > now ? until : undefined
}

export function inside(directory: string, root: string): boolean {
  const path = relative(root, directory)
  return path !== ".." && !path.startsWith("../") && !isAbsolute(path)
}

/**
 * Sessions in work repositories: in a directory under the work root, or in a
 * project whose main checkout is there. OpenCode's worktrees live in its data
 * directory, so only their project ties them to work.
 */
export function workSessions(
  sessions: readonly { id: string; projectID?: string; location: { directory: string } }[],
  projects: readonly { id: string; canonical: string }[],
  root: string,
): Set<string> {
  const work = new Set(projects.filter((project) => inside(project.canonical, root)).map((project) => project.id))
  return new Set(sessions
    .filter((session) => inside(session.location.directory, root) || (session.projectID !== undefined && work.has(session.projectID)))
    .map((session) => session.id))
}
