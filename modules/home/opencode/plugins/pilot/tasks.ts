import { execFile } from "node:child_process"
import { promisify } from "node:util"

// What a phone call needs to know about the user's Taskwarrior tasks up front,
// so "what's left?" needs no tool call. The pilot skill has the full picture.

const exec = promisify(execFile)

/** The fields the summary reads from `task export`. */
export interface TaskLike {
  description: string
  project?: string
  tags?: string[]
  urgency?: number
  /** Taskwarrior's compact UTC time, e.g. 20261116T203000Z. */
  entry?: string
  /** Linked sessions, space-separated `<host>:<session ID>`. */
  opencode?: string
}

export interface Reports {
  startable: TaskLike[]
  agents: TaskLike[]
  waiting: TaskLike[]
  /** Home tasks away from the computer, for while agents work, in the report's order. */
  idle: TaskLike[]
}

const monthMs = 30 * 86_400_000

export function parseTime(value: string | undefined): number | undefined {
  const match = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/.exec(value ?? "")
  if (!match) return undefined
  const [, year, month, day, hour, minute, second] = match.map(Number)
  return Date.UTC(year!, month! - 1, day!, hour!, minute!, second!)
}

/** Weekdays from 9:00 to 17:00 in the user's time zone. */
export function workHours(now: number, timeZone: string): boolean {
  const parts = new Intl.DateTimeFormat("en-US", { timeZone, weekday: "short", hour: "numeric", hourCycle: "h23" })
    .formatToParts(new Date(now))
  const weekday = parts.find((part) => part.type === "weekday")?.value
  const hour = Number(parts.find((part) => part.type === "hour")?.value)
  return weekday !== "Sat" && weekday !== "Sun" && hour >= 9 && hour < 17
}

const isWork = (task: TaskLike) => task.tags?.includes("@work") ?? false

function label(task: TaskLike): string {
  const description = task.description.replace(/\s+/g, " ").trim()
  const short = description.length > 80 ? description.slice(0, 79) + "…" : description
  const where = [task.project, isWork(task) ? "work" : undefined].filter(Boolean).join(", ")
  return `"${short}"${where ? ` (${where})` : ""}`
}

/**
 * Startable tasks less than a month old, by urgency, work tasks first during
 * work hours. Older ones are left out: they need re-examining, not starting.
 */
function freshStartable(startable: TaskLike[], now: number, atWork: boolean): TaskLike[] {
  const stale = (task: TaskLike) => now - (parseTime(task.entry) ?? now) > monthMs
  return startable.filter((task) => !stale(task)).sort((a, b) =>
    (atWork ? Number(isWork(b)) - Number(isWork(a)) : 0) || (b.urgency ?? 0) - (a.urgency ?? 0))
}

/** Fresh startable tasks first, as freshStartable orders them; older ones are only counted. */
export function taskSummary(reports: Reports, now: number, timeZone: string, top = 5): string {
  const atWork = workHours(now, timeZone)
  const fresh = freshStartable(reports.startable, now, atWork)
  const old = reports.startable.length - fresh.length
  return [
    "The user's Taskwarrior tasks, as of their latest words. Load the pilot skill to rank them, link sessions to them, or start one.",
    `- Startable, no session yet: ${fresh.length}.` + (fresh.length
      ? ` First${atWork ? " (work hours: work first)" : ""}: ${fresh.slice(0, top).map(label).join("; ")}.`
      : ""),
    `- In progress, with a session: ${reports.agents.length}.` + (reports.agents.length
      ? ` ${reports.agents.slice(0, top).map(label).join("; ")}.`
      : ""),
    `- Waiting on others: ${reports.waiting.length}.`,
    `- Over a month old, to re-examine rather than start: ${old}.`,
  ].join("\n")
}

// The TUI sidebar's Tasks section (tui.ts): each group's work in flight, paused
// and startable. In flight counts sessions, not tasks: tabs are what the user
// works in, and one session can carry several tasks (an issue and its sub-issue).

export const groups = ["work", "conf", "other"] as const
export type Group = (typeof groups)[number]

/** `+@work` wins over the project, so a work task in project conf counts as work. */
export function group(task: TaskLike): Group {
  if (isWork(task)) return "work"
  if (task.project === "conf" || task.project?.startsWith("conf.")) return "conf"
  return "other"
}

/** What is known of a linked session, by its `<host>:<session ID>` link. */
export interface LinkedSession {
  title?: string
  /** Open in some TUI, or running. */
  live: boolean
}

/** Every name of a list, in order: the sidebar previews the first few and expands to all. */
export type TaskList = string[]

/** The names a list shows unexpanded: the first `top`, or all when only one more is left, so never "+1 more". */
export const preview = (names: readonly string[], top = 2) => names.slice(0, names.length === top + 1 ? top + 1 : top)

export interface GroupTasks {
  group: Group
  /** Live sessions of in-progress tasks, named by their titles, in the agents report's order. */
  inFlight: TaskList
  /** In-progress tasks none of whose sessions is live, by description, in the agents report's order. */
  paused: TaskList
  /** Fresh tasks by urgency, then older ones. */
  startable: TaskList
}

export interface SidebarTasks {
  /** One per group, in `groups` order. */
  groups: GroupTasks[]
  /** Brian's own tasks for while agents work, in the idle report's order. */
  idle: TaskList
}

/** The sidebar wraps and cuts to its width; this only bounds what crosses the RPC, which carries every name. */
const clean = (text: string) => truncate(text.replace(/\s+/g, " ").trim(), 120)
const truncate = (text: string, max: number) => text.length > max ? text.slice(0, max - 1) + "…" : text
const name = (task: TaskLike) => clean(task.description)

/** A task's session links, `<host>:<session ID>`. */
export const links = (task: TaskLike) => task.opencode?.split(/\s+/).filter(Boolean) ?? []

/**
 * A link missing from `sessions` (another host's, or one that couldn't be read)
 * counts as live: only a session known to be closed and idle, or deleted, pauses its task.
 * A task with several live sessions counts under its first. A session counts in
 * the first group of its tasks, in `groups` order.
 */
export function sidebarSummary(
  reports: Pick<Reports, "startable" | "agents"> & Partial<Pick<Reports, "idle">>, now: number, timeZone: string,
  sessions: ReadonlyMap<string, LinkedSession> = new Map(),
): SidebarTasks {
  const fresh = freshStartable(reports.startable, now, workHours(now, timeZone))
  const startable = [...fresh, ...reports.startable.filter((task) => !fresh.includes(task))]
  const live = new Map<string, { title: string; group: Group }>()
  const paused: TaskLike[] = []
  for (const task of reports.agents) {
    // The agents report only has linked tasks; one without links stands alone.
    const linked = links(task)
    const link = linked.length === 0 ? `task:${task.description}` : linked.find((each) => sessions.get(each)?.live ?? true)
    if (link === undefined) {
      paused.push(task)
      continue
    }
    const known = live.get(link)
    if (!known) live.set(link, { title: clean(sessions.get(link)?.title || task.description), group: group(task) })
    else if (groups.indexOf(group(task)) < groups.indexOf(known.group)) known.group = group(task)
  }
  return {
    groups: groups.map((each) => ({
      group: each,
      inFlight: [...live.values()].filter((item) => item.group === each).map((item) => item.title),
      paused: paused.filter((task) => group(task) === each).map(name),
      startable: startable.filter((task) => group(task) === each).map(name),
    })),
    idle: (reports.idle ?? []).map(name),
  }
}

/**
 * A name word-wrapped to `room` columns on at most `lines` lines, the last cut
 * at its end with "…". A word longer than a line is broken. No room known: one line.
 */
export function wrapName(name: string, room: number, lines = 2): string[] {
  if (room <= 1) return [name]
  const wrapped: string[] = []
  let rest = name
  while (rest.length > room && wrapped.length < lines - 1) {
    const space = rest.lastIndexOf(" ", room)
    const cut = space > 0 ? space : room
    wrapped.push(rest.slice(0, cut).trimEnd())
    rest = rest.slice(cut).trimStart()
  }
  wrapped.push(rest.length > room ? rest.slice(0, room - 1).trimEnd() + "…" : rest)
  return wrapped
}

/** Runs the reports the summary needs; any failure fails the whole read. */
export async function readReports(task: string, signal: AbortSignal): Promise<Reports> {
  const run = async (report: string) => {
    // rc.hooks=0: exports are reads; an on-launch hook has nothing to do here.
    const { stdout } = await exec(task, ["rc.verbose=nothing", "rc.hooks=0", "export", report], { signal, maxBuffer: 16 << 20 })
    return JSON.parse(stdout) as TaskLike[]
  }
  const [startable, agents, waiting, idle] = await Promise.all([run("startable"), run("agents"), run("waiting"), run("idle")])
  return { startable, agents, waiting, idle }
}
