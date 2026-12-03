import { execFile } from "node:child_process"
import { promisify } from "node:util"

import type { OpenCodeClient } from "@opencode/client"

import { wake } from "./monitor.ts"
import { clean, truncate } from "./overview.ts"
import { client, ForeignProcess } from "./state.ts"

// Wakes the user's pilot session with a [Task update] when a Taskwarrior task is
// completed or deleted, or a new one appears, whoever made the change: the user, an agent, or
// the import on narvi, whose tasks arrive here through `task sync`. Hooks would
// miss synced changes, so this compares `task export` snapshots. It polls: even
// read-only task commands write to the database, so watching the file would
// retrigger on every export, its own included.

const exec = promisify(execFile)

/** A full export takes ~30ms; changes from other machines arrive every 5 minutes with `task sync`. */
const pollMs = 60_000

export const taskUpdateDescription = "Task update"

/** The fields read from `task export`. */
export interface TaskRecord {
  uuid: string
  status: string
  description: string
  project?: string
  tags?: string[]
  /** Set on the daily and weekly routine tasks task-dailies creates; never reported. */
  routine?: string
  /** Linked sessions, space-separated `<host>:<session ID>`. */
  opencode?: string
  linearidentifier?: string
  /** Claimed worktrees, space-separated `<host>:<directory>`. */
  worktrees?: string
}

export interface TaskChanges {
  /** Completed or deleted: either way its sessions and worktrees are done with. */
  closed: TaskRecord[]
  added: TaskRecord[]
}

const open = (status: string | undefined) => status === "pending" || status === "waiting"

/** Tasks completed or deleted since the previous snapshot (UUID → status), and tasks new to it that are open. */
export function taskChanges(previous: ReadonlyMap<string, string>, current: readonly TaskRecord[]): TaskChanges {
  const closed: TaskRecord[] = []
  const added: TaskRecord[] = []
  for (const task of current) {
    if (task.routine) continue
    const before = previous.get(task.uuid)
    if (before === undefined) {
      if (open(task.status)) added.push(task)
    } else if (open(before) && (task.status === "completed" || task.status === "deleted")) {
      closed.push(task)
    }
  }
  return { closed, added }
}

/** The pilot skill's inbox: no next, someday or waiting tag. */
const inbox = (task: TaskRecord) => !task.tags?.some((tag) => tag === "next" || tag === "someday" || tag === "waiting")

function item(task: TaskRecord, extra: (string | undefined)[]): string {
  const about = [task.project, task.linearidentifier, ...extra].filter(Boolean).join(", ")
  return `- "${truncate(clean(task.description), 120)}"${about ? ` (${about})` : ""} [${task.uuid}]`
}

export function taskUpdateText(changes: TaskChanges): string {
  return [
    "[Task update] Not from the user: their Taskwarrior tasks changed.",
    ...(changes.closed.length ? [
      "Closed:",
      ...changes.closed.map((task) => item(task, [task.status, task.opencode ? `sessions ${task.opencode}` : "no session"])),
    ] : []),
    ...(changes.added.length ? [
      "New:",
      ...changes.added.map((task) => item(task, [inbox(task) ? "inbox" : task.tags?.join(" ")])),
    ] : []),
    "Handle it as the pilot skill's \"Task updates\" section says.",
  ].join("\n")
}

export async function exportTasks(task: string, signal: AbortSignal): Promise<TaskRecord[]> {
  // rc.hooks=0: exports are reads; an on-launch hook has nothing to do here.
  const { stdout } = await exec(task, ["rc.verbose=nothing", "rc.hooks=0", "export"], { signal, maxBuffer: 64 << 20 })
  return JSON.parse(stdout) as TaskRecord[]
}

/** The most recently updated top-level session on the pilot agent, if any. */
export async function pilotSession(api: OpenCodeClient, agent: string, signal: AbortSignal): Promise<string | undefined> {
  const page = await api.session.list({ limit: 50, parentID: null, archived: false }, { signal })
  return page.data.filter((session) => session.agent === agent).sort((a, b) => b.time.updated - a.time.updated)[0]?.id
}

export class TaskWatcher {
  private readonly stop = new AbortController()
  private timer: ReturnType<typeof setInterval> | undefined
  private busy = false
  private readonly task: string
  private readonly agent: string
  /** UUID → status as of the last check; the first check only records it. */
  snapshot: Map<string, string> | undefined

  constructor(task: string, agent: string, snapshot: Map<string, string> | undefined) {
    this.task = task
    this.agent = agent
    this.snapshot = snapshot
  }

  start() {
    if (this.timer) return
    this.timer = setInterval(() => void this.tick(), pollMs)
    void this.tick()
  }

  close() {
    this.stop.abort()
    clearInterval(this.timer)
  }

  private async tick() {
    if (this.busy || this.stop.signal.aborted) return
    this.busy = true
    try {
      await this.check()
    } catch (error) {
      if (error instanceof ForeignProcess) this.close()
      else if (!this.stop.signal.aborted) console.error("OpenCode pilot task updates:", error)
    } finally {
      this.busy = false
    }
  }

  private async check() {
    const signal = AbortSignal.any([this.stop.signal, AbortSignal.timeout(15_000)])
    // Only the shared service reports, or every `opencode run` would too.
    const api = await client()
    const tasks = await exportTasks(this.task, signal)
    const current = new Map(tasks.map((task) => [task.uuid, task.status]))
    const previous = this.snapshot
    if (!previous) {
      this.snapshot = current
      return
    }
    const changes = taskChanges(previous, tasks)
    if (changes.closed.length || changes.added.length) {
      const sessionID = await pilotSession(api, this.agent, signal)
      if (!sessionID) {
        console.error(`OpenCode pilot task updates: no ${this.agent} session; dropped ${changes.closed.length} closed and ${changes.added.length} new`)
      } else {
        // Queued: not urgent enough to cut into what the pilot is doing for the user.
        await wake(api, { sessionID, text: taskUpdateText(changes), description: taskUpdateDescription, delivery: "queue" }, signal)
      }
    }
    // Only after a successful send: a failed one is retried at the next check.
    this.snapshot = current
  }
}

// One watcher per server process; global plugins are instantiated per location.
// A code reload replaces it, keeping its snapshot so nothing between is missed.
const generation = import.meta.url
const host = globalThis as typeof globalThis & { __confOpenCodeTaskWatcher?: { generation: string; watcher: TaskWatcher } }

export function watchTasks(task: string, agent: string) {
  const existing = host.__confOpenCodeTaskWatcher
  if (existing?.generation === generation) return
  existing?.watcher.close()
  const created = new TaskWatcher(task, agent, existing?.watcher.snapshot)
  host.__confOpenCodeTaskWatcher = { generation, watcher: created }
  created.start()
}
