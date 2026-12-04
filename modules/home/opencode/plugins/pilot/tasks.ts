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
}

export interface Reports {
  startable: TaskLike[]
  agents: TaskLike[]
  waiting: TaskLike[]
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

// The TUI sidebar's Tasks section (tui.ts): each group's in-flight and startable tasks.

export const groups = ["work", "conf", "other"] as const
export type Group = (typeof groups)[number]

/** `+@work` wins over the project, so a work task in project conf counts as work. */
export function group(task: TaskLike): Group {
  if (isWork(task)) return "work"
  if (task.project === "conf" || task.project?.startsWith("conf.")) return "conf"
  return "other"
}

export interface TaskList {
  /** Every task of the group in the report. */
  count: number
  /** The first few descriptions; all of them when only one more would be left, so never "+1 more". */
  names: string[]
}

export interface GroupTasks {
  group: Group
  /** As the agents report lists them. */
  inFlight: TaskList
  /** Names are fresh tasks by urgency, then older ones. */
  startable: TaskList
}

export interface SidebarTasks {
  /** One per group, in `groups` order. */
  groups: GroupTasks[]
}

/** The sidebar truncates to its width; this only bounds what crosses the RPC. */
const name = (task: TaskLike) => truncate(task.description.replace(/\s+/g, " ").trim(), 120)
const truncate = (text: string, max: number) => text.length > max ? text.slice(0, max - 1) + "…" : text

export function sidebarSummary(reports: Pick<Reports, "startable" | "agents">, now: number, timeZone: string, top = 2): SidebarTasks {
  const fresh = freshStartable(reports.startable, now, workHours(now, timeZone))
  const startable = [...fresh, ...reports.startable.filter((task) => !fresh.includes(task))]
  // A "+1 more" line takes the room of the task it stands for.
  const list = (each: Group, ordered: TaskLike[]): TaskList => {
    const tasks = ordered.filter((task) => group(task) === each)
    return { count: tasks.length, names: tasks.slice(0, tasks.length === top + 1 ? top + 1 : top).map(name) }
  }
  return {
    groups: groups.map((each) => ({
      group: each,
      inFlight: list(each, reports.agents),
      startable: list(each, startable),
    })),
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
  const [startable, agents, waiting] = await Promise.all([run("startable"), run("agents"), run("waiting")])
  return { startable, agents, waiting }
}
