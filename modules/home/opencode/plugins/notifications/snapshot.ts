import type { OpenCodeClient } from "@opencode/client"
import { basename } from "node:path"
import { setTimeout as sleep } from "node:timers/promises"

import { attribute } from "./browser.ts"
import type { Handoff, PendingHandoff, RunningTool } from "./browser.ts"

type SessionInfo = Awaited<ReturnType<OpenCodeClient["session"]["get"]>>
export type Session = Pick<SessionInfo, "id" | "parentID" | "projectID" | "title" | "location" | "time" | "outcome" | "agent">

export interface Snapshot {
  sessions: readonly Session[]
  active: Readonly<Record<string, unknown>>
  /** `message` is auto mode's reason for asking (plugins/auto-mode), when it gave one. */
  permissions: readonly { sessionID: string; id?: string; message?: string | null }[]
  forms: readonly { sessionID: string; id?: string }[]
  handoffs: readonly Handoff[]
}

export interface Notification {
  summary: string
  body: string
  key: string
  sessionID: string
  /** The browse tab a click shows, when the top row is a browser handoff. */
  tab: string
}

async function runningTools(client: OpenCodeClient, sessionIDs: readonly string[], signal: AbortSignal) {
  return new Map(await Promise.all(sessionIDs.map(async (sessionID) => {
    // A running tool call belongs to the session's latest assistant message.
    const page = await client.message.list({ sessionID, limit: 1, order: "desc", type: "assistant" }, { signal })
    const tools: RunningTool[] = page.data.flatMap((message) => message.type === "assistant" ? message.content : [])
      .flatMap((part) => part.type === "tool" && part.state.status === "running" ? [{ name: part.name, input: part.state.input }] : [])
    return [sessionID, tools] as const
  })))
}

export async function snapshot(
  client: OpenCodeClient,
  signal: AbortSignal,
  readHandoffs?: (signal: AbortSignal) => Promise<PendingHandoff[]>,
): Promise<Snapshot> {
  const options = { signal }
  const sessions = new Map<string, Session>()
  let cursor: string | undefined
  do {
    const page = await client.session.list({ limit: 500, cursor }, options)
    for (const session of page.data) sessions.set(session.id, session)
    cursor = page.cursor.next ?? undefined
  } while (cursor)

  const [active, locations] = await Promise.all([
    client.session.active(options),
    client.debug.location.list(options),
  ])
  const busy = Object.keys(active)
  const [requests, pending] = await Promise.all([
    // Pending forms and permissions live in location-scoped memory. Inspect loaded
    // locations rather than activating every historical worktree to look for them.
    Promise.all(locations.map(async (location) => {
      const [permissions, forms] = await Promise.all([
        client.permission.request.list({ location }, options),
        client.form.list({ location }, options),
      ])
      return { permissions: permissions.data, forms: forms.data }
    })),
    // An agent blocked in handoff() is still running its tool call.
    readHandoffs && busy.length ? readHandoffs(signal) : [],
  ])
  const running = pending.length ? await runningTools(client, busy, signal) : new Map<string, RunningTool[]>()

  return {
    sessions: [...sessions.values()],
    active,
    permissions: requests.flatMap((request) => request.permissions),
    forms: requests.flatMap((request) => request.forms),
    handoffs: attribute(pending, running),
  }
}

export async function confirmedSnapshot(
  read: () => Promise<Snapshot>,
  signal: AbortSignal,
  request: () => void,
): Promise<Snapshot> {
  const first = await read()
  if (!first.permissions.length) return first
  // HACK: auto approvals (the TUI's auto-accept answers asks client-side, after
  // the server has listed them) briefly appear in the same pending inventory as
  // human prompts. Confirm against a fresh snapshot; keep no waiting-session cache.
  // Upstream: anomalyco/opencode#47545
  // Remove when: anomalyco/opencode#47545 is fixed in the deployed OpenCode (auto-approved asks never show as pending).
  const identity = (permission: Snapshot["permissions"][number]) => JSON.stringify([permission.sessionID, permission.id])
  const candidates = new Set(first.permissions.map(identity))
  await sleep(1000, undefined, { signal })
  const current = await read()
  const permissions = current.permissions.filter((permission) => candidates.has(identity(permission)))
  // Requests born during confirmation need their own full grace period, even
  // when their event arrived before this read or the stream missed that event.
  if (permissions.length !== current.permissions.length) request()
  return { ...current, permissions }
}

const statuses = {
  permission: { order: 0, icon: "🔐", label: "approval needed" },
  browser: { order: 1, icon: "🌐", label: "browser" },
  question: { order: 2, icon: "❓", label: "question" },
  failed: { order: 3, icon: "!", label: "failed" },
  ready: { order: 4, icon: "✓", label: "ready" },
} as const
type Kind = keyof typeof statuses

function text(value: string): string {
  return value.replace(/[\x00-\x1f\x7f]/g, " ").replace(/\s+/g, " ").trim()
}

function truncate(value: string, length = 80): string {
  return value.length > length ? value.slice(0, length - 1) + "…" : value
}

function escape(value: string): string {
  return value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
}

/**
 * `quietAgents` run sessions nobody reads at a screen, such as the phone's voice
 * delegator: their replies are not news, but their approvals and questions are.
 */
export function notification(
  state: Snapshot,
  attached: ReadonlySet<string>,
  workspaces: ReadonlyMap<string, string> = new Map(),
  quietAgents: ReadonlySet<string> = new Set(),
): Notification {
  const sessions = new Map(state.sessions.map((session) => [session.id, session]))
  const waiting = new Map<string, { session: Session; kind: Kind; reasons: Set<string>; handoff?: Handoff; detail?: string }>()
  const root = (id: string): Session | undefined => {
    let session = sessions.get(id)
    const visited = new Set<string>()
    while (session?.parentID && !visited.has(session.id)) {
      visited.add(session.id)
      const parent = sessions.get(session.parentID)
      if (!parent) break
      session = parent
    }
    return session
  }
  const add = (session: Session | undefined, kind: Kind, reason: string, handoff?: Handoff, detail?: string) => {
    if (!session || !attached.has(session.id) || session.time.archived !== undefined) return
    const previous = waiting.get(session.id)
    const reasons = previous?.reasons ?? new Set<string>()
    reasons.add(reason)
    if (!previous || statuses[kind].order < statuses[previous.kind].order) {
      waiting.set(session.id, {
        session,
        kind,
        reasons,
        ...(handoff === undefined ? {} : { handoff }),
        ...(detail ? { detail } : {}),
      })
    } else if (previous.kind === kind && detail && !previous.detail) {
      previous.detail = detail
    }
  }

  for (const session of sessions.values()) {
    if (session.parentID || state.active[session.id] || session.outcome === "interrupted") continue
    if (session.agent !== undefined && quietAgents.has(session.agent)) continue
    if (session.time.idle !== undefined && session.time.idle > (session.time.viewed ?? 0)) {
      add(session, session.outcome === "failed" ? "failed" : "ready", `idle:${session.time.idle}`)
    }
  }
  // Child requests need the user's attention too, but belong on their parent's row.
  for (const form of state.forms) add(root(form.sessionID), "question", `form:${form.id}`)
  // The earliest handoff names the row; each one is its own delivery.
  const handoffs = state.handoffs.toSorted((a, b) => a.startedAt.localeCompare(b.startedAt) || a.tab - b.tab)
  for (const handoff of handoffs) {
    add(root(handoff.sessionID), "browser", `handoff:${handoff.tab}:${handoff.startedAt}`, handoff)
  }
  for (const permission of state.permissions) {
    add(root(permission.sessionID), "permission", `permission:${permission.id}`, undefined, permission.message ?? undefined)
  }

  const rows = [...waiting.values()].map(({ session, kind, reasons, handoff, detail }) => {
    const project = text(basename(session.location.directory) || session.location.directory)
    const title = text(session.title ?? session.id)
    return { id: session.id, kind, reasons: [...reasons].sort(), label: `${project} · ${title}`, handoff, detail }
  }).sort((a, b) => statuses[a.kind].order - statuses[b.kind].order || a.label.localeCompare(b.label) || a.id.localeCompare(b.id))
  const labels = new Map<string, number>()
  for (const row of rows) labels.set(row.label, (labels.get(row.label) ?? 0) + 1)

  return {
    sessionID: rows[0]?.id ?? "",
    tab: rows[0]?.handoff === undefined ? "" : String(rows[0].handoff.tab),
    key: JSON.stringify(rows.map(({ id, reasons }) => [id, reasons])),
    summary: rows.length ? `OpenCode · ${rows.length} session${rows.length === 1 ? "" : "s"} waiting` : "",
    body: rows.map((row) => {
      const status = statuses[row.kind]
      const suffix = labels.get(row.label)! > 1 ? ` (${row.id.slice(-6)})` : ""
      const workspace = workspaces.get(row.id)
      const prefix = workspace ? `ws ${text(workspace)} · ` : ""
      const said = row.handoff?.message ?? row.detail
      const detail = said === undefined ? "" : `: ${truncate(text(said))}`
      return `${status.icon} ${escape(prefix + row.label + suffix)} — ${escape(status.label + detail)}`
    }).join("\n"),
  }
}

export function relevantEvent(type: string): boolean {
  return /^(server\.connected|server\.instance\.disposed|permission\.(asked|replied)|form\.(created|replied|cancelled)|session\.(created|deleted|renamed|moved|viewed|forked|updated|idle|status|execution\.(started|succeeded|failed|interrupted)|inbox\.(enqueued|delivered|cancelled|delivery\.changed)))$/.test(type)
}
