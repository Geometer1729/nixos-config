import { homedir, hostname } from "node:os"
import { basename, join } from "node:path"

import { Plugin } from "@opencode/plugin"

import { automaticTitle, isDelegation, parseModel, VoiceSessions } from "./delegation.ts"
import { excerpts, type MessageLike, minutesAgo, overview, type Row, search } from "./overview.ts"
import { client, readState, rowFor, unarchivedRoots } from "./state.ts"
import { monitor } from "./monitor.ts"
import { Pilot, type Tasks } from "./rpc.ts"
import { readReports, type SidebarTasks, taskSummary } from "./tasks.ts"
import { exportTasks, sidebar, taskUpdateDescription, watchTasks } from "./taskupdates.ts"
import { settles, waitUntil } from "./wait.ts"
import {
  claims, closedSessions, freeBytes, isOpen, keeps, listWorktrees, openDirectories, openSessions, type Places, prune, taskLabel, tuiDirectories, within,
  type Worktree,
} from "./worktrees.ts"

// The pilot keeps track of the user's work: session tools (list, read, send,
// wait) for the pilot agent and phone calls, and on a call, a live overview of
// every session and of the user's Taskwarrior tasks. Phone calls come from the
// phone apps' OpenCode Session Delegator, which also gets the phone-side
// ios_voice_* tools the apps act on when a delegator session calls them. The
// apps read those calls' inputs from the session's event stream, so the tools
// themselves only acknowledge. ios_voice_open_session is not here: the phone
// hosts it over client MCP during a call.

const guidance = `You are running the user's live phone voice call. Their speech arrives as [Voice delta] lines, transcribed and possibly misheard; your final reply is read aloud. Answer in one to three short spoken sentences unless they ask for detail, with no Markdown, IDs, paths or code.
You manage the user's other OpenCode sessions on this computer. Coding work happens by messaging the session that owns it with pilot_send_message, only when the user asks for it; do it yourself only when the user asks you to.
- The "pilot-sessions" context lists every session that is working, waiting on the user, or finished, as of the user's latest words. Answer status questions from it, call pilot_sessions to search or list more, and pilot_read_session for what a session actually said.
- The "pilot-tasks" context summarizes the user's Taskwarrior tasks: what can be started, what is in progress, what waits on others. Answer "what's left" and "what's next" from it. Load the pilot skill for the full picture or to start a task.
- After sending work, or when the user wants to hear when a session finishes, call ios_voice_watch_session for it and end your turn: the phone announces its reply when it lands.
- Call pilot_wait only when you must act on a result in this turn ("when it's done, tell the other one to…"), or the user wants to know when a session needs them (an approval or question, which the phone doesn't announce). Say what you're waiting for with ios_voice_say first. If pilot_wait returns because the user spoke, answer them first; wait again only if they still want it.
- Always end your turn with a short spoken reply, even after ios_voice_say, except after a [Session update] or [Task update].
- A [Session update] message is not from the user: it says another session finished or needs the user. Tell them right away with ios_voice_say in one or two short sentences, then end your turn without another reply. If it interrupted a pilot_wait the user still wants, call pilot_wait again after speaking.
- A [Task update] message is not from the user either: a Taskwarrior task was completed, deleted, or a new one appeared. Do the pilot skill's bookkeeping for it quietly. Tell the user with ios_voice_say only if it matters to them right now, such as a task they asked about or are waiting on; otherwise keep it for when it's relevant. Then end your turn without another reply.
- Send with delivery "queue" when the work should start after the session's current work ("when it's done, also…"); otherwise steer.
- A session that needs approval or asked a question is blocked until the user answers it on a screen; tell them which one.
- To put a session on the phone's screen, use the phone's open-session tool when it is available.
- Never say something happened unless a tool confirmed it.`

const phoneTools = ["ios_voice_say", "ios_voice_watch_session", "ios_voice_pin_session", "ios_voice_end_call"]
const sessionTools = [
  "pilot_sessions", "pilot_read_session", "pilot_send_message", "pilot_create_session", "pilot_interrupt_session", "pilot_wait",
  "pilot_worktrees",
]

const sessionID = { type: "string", description: "A session ID from the pilot-sessions context or pilot_sessions" }

type Input = Record<string, unknown>
const text = (input: Input, key: string) => typeof input[key] === "string" ? (input[key] as string).trim() : ""
const integer = (input: Input, key: string, fallback: number, max: number) => {
  const value = input[key]
  return typeof value === "number" && Number.isFinite(value) ? Math.min(Math.max(1, Math.round(value)), max) : fallback
}
const json = (value: unknown) => ({ content: JSON.stringify(value) })

const report = (error: unknown) => console.error("OpenCode pilot:", error)

function bounded<T>(promise: Promise<T>, ms: number): Promise<T | undefined> {
  return Promise.race([promise, new Promise<undefined>((resolve) => setTimeout(resolve, ms))])
}

/** When pilot_send_message last sent each session work, so a wait right after can tell its result apart. */
const sent = new Map<string, number>()

const describe = (row: Row, now: number) => ({
  id: row.id,
  title: row.title,
  project: row.project,
  directory: row.directory,
  status: row.status,
  ...(row.detail ? { detail: row.detail } : {}),
  updated_minutes_ago: minutesAgo(row.updated, now),
})

export default Plugin.define({
  id: "local.pilot",
  async setup(ctx) {
    const agent = typeof ctx.options.agent === "string" ? ctx.options.agent : undefined
    const model = parseModel(ctx.options.model)
    const task = typeof ctx.options.task === "string" ? ctx.options.task : undefined
    const timeZone = typeof ctx.options.timezone === "string" ? ctx.options.timezone : "UTC"
    const places: Places | undefined = typeof ctx.options.git === "string" && typeof ctx.options.workDirectory === "string"
      ? {
        git: ctx.options.git,
        work: ctx.options.workDirectory,
        opencode: join(process.env.XDG_DATA_HOME || join(homedir(), ".local/share"), "opencode", "worktree"),
      }
      : undefined
    const voiceSessions = new VoiceSessions()
    const announced = new Map<string, string>()
    if (task && agent) watchTasks(task, agent, timeZone)

    // The TUI sidebar's Tasks section (tui.ts).
    const rpc = await ctx.rpc.register(Pilot, {
      tasks: async (): Promise<Tasks> => {
        const summary = sidebar().summary
        return summary ? { summary } : {}
      },
    })
    const emit = (summary: SidebarTasks) => {
      rpc.events.emit("tasks", { summary }).catch(report)
    }
    sidebar().emitters.add(emit)

    const latestReply = async (id: string, signal: AbortSignal) => {
      const api = await client()
      const page = await api.message.list({ sessionID: id, limit: 5, order: "desc", type: "assistant" }, { signal })
      return excerpts(page.data as unknown as MessageLike[], 800).find((line) => !line.startsWith("Agent: (no text)"))
    }

    // HACK: the phone apps' Automatic mode creates a plain "Voice" session with
    // the server's default agent and model, and can't be told which to use, so
    // move it to the pilot agent and the call's model once.
    // Remove when: the phone apps' delegator lets you choose the agent and model of its Automatic session.
    //
    // A picked or viewed session keeps its own agent and model.
    const adopt = async (id: string) => {
      if (!agent) return
      const session = await ctx.session.get({ sessionID: id })
      if (session.parentID || session.title?.trim() !== automaticTitle || session.agent === agent) return
      await ctx.session.switchAgent({ sessionID: id, agent })
      if (model) await ctx.session.switchModel({ sessionID: id, model })
    }

    // Each overview rides on a session instruction entry, so a change is announced
    // at the turn's first step instead of rewriting the cached prompt every call.
    const put = async (id: string, key: string, value: string) => {
      if (announced.get(`${id} ${key}`) === value) return
      await ctx.session.instructions.entry.put({ sessionID: id, key, value })
      announced.set(`${id} ${key}`, value)
    }
    const announceSessions = async (id: string) => {
      const state = await readState(await client(), AbortSignal.timeout(4000), { limit: 25 })
      await put(id, "pilot-sessions", overview(state.rows.filter((row) => row.id !== id)))
    }
    const announceTasks = async (id: string) => {
      if (!task) return
      const reports = await readReports(task, AbortSignal.timeout(4000))
      await put(id, "pilot-tasks", taskSummary(reports, Date.now(), timeZone))
    }

    await ctx.session.hook("prompt", async (event) => {
      if (!isDelegation(event.prompt.text)) return
      voiceSessions.mark(event.sessionID)
      monitor().heard(event.sessionID)
      // Admission waits for these; a slow server must not hold the user's words.
      await bounded(Promise.all([
        adopt(event.sessionID).catch(report),
        announceSessions(event.sessionID).catch(report),
        announceTasks(event.sessionID).catch(report),
      ]), 3000)
    })

    // A call gets the call guidance and every tool. The pilot agent elsewhere
    // (a desktop pilot session) gets the session tools; others get none.
    await ctx.session.hook("context", (event) => {
      if (voiceSessions.has(event.sessionID)) {
        event.system.push({ type: "text", text: guidance })
        return
      }
      for (const name of phoneTools) delete event.tools[name]
      if (event.agent !== agent) for (const name of sessionTools) delete event.tools[name]
    })

    await ctx.tool.transform((tools) => {
      // Direct tools: the phone only sees top-level calls, and Code Mode adds a round trip.
      const add = (tool: Parameters<typeof tools.add>[0]) => tools.add({ ...tool, options: { codemode: false } })

      // The phone apps match these names and input fields exactly.
      add({
        name: "ios_voice_say",
        description: "Say a short status line aloud on the user's voice call right away, while you keep working, such as before a long wait. Your final reply is spoken anyway; don't repeat it here.",
        input: {
          type: "object",
          properties: { text: { type: "string", minLength: 1, description: "One short spoken sentence" } },
          required: ["text"],
          additionalProperties: false,
        },
        execute: async () => ({ content: "Spoken on the call, if one is active." }),
      })
      add({
        name: "ios_voice_watch_session",
        description: "Have the phone announce a session's reply aloud when its current work finishes, so you can end your turn instead of waiting. Use after sending work to another session, or when the user wants to hear when one finishes. Works only during this call.",
        input: {
          type: "object",
          properties: {
            session_id: sessionID,
            note: { type: "string", description: "What the user is waiting to hear, in a few words" },
          },
          required: ["session_id"],
          additionalProperties: false,
        },
        execute: async (raw) => {
          // The phone announces it, so the session-update monitor stays quiet about its next result.
          const id = text(raw as Input, "session_id")
          if (id) monitor().watch(id)
          return { content: "The phone will announce that session's reply when it finishes." }
        },
      })
      add({
        name: "ios_voice_pin_session",
        description: "Pin or unpin a session on the phone's home screen.",
        input: {
          type: "object",
          properties: { session_id: sessionID, pinned: { type: "boolean" } },
          required: ["session_id", "pinned"],
          additionalProperties: false,
        },
        execute: async () => ({ content: "Done on the phone." }),
      })
      add({
        name: "ios_voice_end_call",
        description: "Hang up the voice call after your current reply, when the user says goodbye or asks to end the call.",
        input: { type: "object", properties: {}, additionalProperties: false },
        execute: async () => {
          monitor().hungUp()
          return { content: "The call ends after your reply." }
        },
      })

      add({
        name: "pilot_sessions",
        description: "List the user's OpenCode sessions, most urgent first (needs approval, question, working, failed, finished), or search them by words from the title or project, forgiving word order and mishearings.",
        input: {
          type: "object",
          properties: {
            query: { type: "string", description: "Words from the session title or project" },
            limit: { type: "integer", minimum: 1, maximum: 50 },
          },
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const input = raw as Input
          const query = text(input, "query")
          const limit = integer(input, "limit", 15, 50)
          const state = await readState(await client(), context.signal, { limit: query ? 100 : limit + 1 })
          const others = state.rows.filter((row) => row.id !== context.sessionID)
          const found = query ? search(others, query) : others
          const now = Date.now()
          return json({ sessions: found.slice(0, limit).map((row) => describe(row, now)), more: Math.max(0, found.length - limit) })
        },
      })

      add({
        name: "pilot_read_session",
        description: "Read what a session said recently and whether it is working or waiting on the user. Messages are text excerpts, oldest first.",
        input: {
          type: "object",
          properties: { session_id: sessionID, limit: { type: "integer", minimum: 1, maximum: 30 } },
          required: ["session_id"],
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const input = raw as Input
          const id = text(input, "session_id")
          const api = await client()
          const [state, page] = await Promise.all([
            readState(api, context.signal, { limit: 0, include: [id] }),
            api.message.list({ sessionID: id, limit: integer(input, "limit", 8, 30), order: "desc" }, { signal: context.signal }),
          ])
          const row = rowFor(state, id)
          return json({
            session: row ? describe(row, Date.now()) : { id },
            messages: excerpts([...(page.data as unknown as MessageLike[])].reverse()),
          })
        },
      })

      add({
        name: "pilot_send_message",
        description: "Send the user's request to another session, whose agent does the work. Only when the user asked for it. Steer (default) reaches it at its next step; queue runs after its current work. On a call, then call ios_voice_watch_session for it.",
        input: {
          type: "object",
          properties: {
            session_id: sessionID,
            text: { type: "string", minLength: 1, description: "A clear instruction keeping the user's exact intent, not a transcript" },
            delivery: { type: "string", enum: ["steer", "queue"] },
          },
          required: ["session_id", "text"],
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const input = raw as Input
          const id = text(input, "session_id")
          const delivery = input.delivery === "queue" ? "queue" : "steer"
          const api = await client()
          // Like a typed steer, move a blocking shell to the background so the agent reads it next.
          if (delivery === "steer") {
            await api.session.background({ sessionID: id }, { signal: AbortSignal.any([context.signal, AbortSignal.timeout(1500)]) })
              .catch(() => undefined)
          }
          const call = voiceSessions.has(context.sessionID)
          await api.session.prompt({
            sessionID: id,
            delivery,
            text: call
              ? `${text(input, "text")}\n\n(Relayed from the user's voice call: lead your reply with one or two plain sentences that can be read aloud.)`
              : text(input, "text"),
          }, { signal: context.signal })
          sent.set(id, Date.now())
          return { content: call ? `Sent (${delivery}). Call ios_voice_watch_session for ${id} so the phone announces the reply.` : `Sent (${delivery}).` }
        },
      })

      add({
        name: "pilot_create_session",
        description: "Start a new session in a project directory on this computer, optionally with its first request. Use pilot_sessions to find a project's directory.",
        input: {
          type: "object",
          properties: {
            directory: { type: "string", description: "A project or worktree directory" },
            title: { type: "string" },
            text: { type: "string", description: "The first request, as a clear instruction" },
          },
          required: ["directory"],
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const input = raw as Input
          const directory = text(input, "directory").replace(/\/+$/, "")
          const api = await client()
          const projects = await api.project.list({ archived: false }, { signal: context.signal })
          if (!projects.some((project) => project.canonical === directory || project.sandboxes.includes(directory))) {
            return json({
              error: "Not a known project directory; no session was created.",
              known: projects.map((project) => project.canonical),
            })
          }
          const title = text(input, "title")
          const created = await api.session.create({ location: { directory }, ...(title ? { title } : {}) }, { signal: context.signal })
          const first = text(input, "text")
          if (first) {
            await api.session.prompt({ sessionID: created.id, text: first }, { signal: context.signal })
            sent.set(created.id, Date.now())
          }
          return json({ session_id: created.id, started: !!first })
        },
      })

      add({
        name: "pilot_interrupt_session",
        description: "Stop a session's current work.",
        input: {
          type: "object",
          properties: { session_id: sessionID },
          required: ["session_id"],
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const id = text(raw as Input, "session_id")
          const result = await (await client()).session.interrupt({ sessionID: id }, { signal: context.signal })
          return json(result)
        },
      })

      add({
        name: "pilot_worktrees",
        description: "List the worktrees of the user's work repositories (OpenCode's and ~/Code/work/wts) and what keeps each: open tasks claiming it (Linear ID in the branch, or the task's worktrees UDA), uncommitted or untracked files, commits not on origin's default branch, unarchived sessions (with their status), archived sessions still open in a TUI, running TUIs started in it. With prune: true, also remove every worktree nothing keeps, delete its branch if merged, and report the space freed. With closed (UUIDs of completed or deleted tasks), first archive those tasks' idle sessions: linked ones, and those in worktrees they claimed; then prune.",
        input: {
          type: "object",
          properties: {
            prune: { type: "boolean", description: "Remove the worktrees nothing keeps. Default false: only list." },
            closed: {
              type: "array",
              items: { type: "string" },
              description: "UUIDs of tasks just completed or deleted: archive their idle sessions, then prune.",
            },
          },
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          if (!places) return json({ error: "The pilot plugin needs the git and workDirectory options for worktrees." })
          const input = raw as Input
          const closedIDs = Array.isArray(input.closed) ? input.closed.filter((id): id is string => typeof id === "string" && !!id.trim()) : []
          const api = await client()
          const signal = context.signal
          const host = hostname()
          const [{ worktrees, warnings }, roots, tasks] = await Promise.all([
            listWorktrees(places, signal),
            unarchivedRoots(api, signal),
            task
              ? exportTasks(task, signal).catch((error: Error) => {
                warnings.push(`Taskwarrior tasks could not be read, so every worktree is kept: ${error.message}`)
                return undefined
              })
              : Promise.resolve(undefined),
          ])
          const openTasks = tasks?.filter(isOpen) ?? []
          for (const worktree of worktrees) {
            if (tasks) worktree.tasks = openTasks.filter((item) => claims(item, worktree, host)).map(taskLabel)
          }

          // Closing tasks archives their idle sessions before the prune.
          const closed = closedIDs.flatMap((id) => tasks?.find((item) => item.uuid === id && !isOpen(item)) ?? [])
          const notClosed = closedIDs.filter((id) => !closed.some((item) => item.uuid === id))
          const candidates = new Set(closedSessions(closed, openTasks, worktrees,
            roots.map((session) => ({ id: session.id, directory: session.location.directory })), host))
          const matched = new Map(worktrees.map((worktree) => [worktree.directory,
            roots.filter((session) => within(session.location.directory, worktree.directory))]))
          const ids = [...new Set([...[...matched.values()].flat().map((session) => session.id), ...candidates])]
          const state = ids.length ? await readState(api, signal, { limit: 0, include: ids }) : undefined
          const statusOf = (id: string) => (state && rowFor(state, id)?.status) ?? "idle"
          const archived: { id: string; title: string }[] = []
          const left: { id: string; title: string; status: string }[] = []
          for (const session of roots.filter((item) => candidates.has(item.id))) {
            const title = session.title ?? ""
            // Working, waiting on the user, or a result they haven't read: theirs to look at first.
            if (statusOf(session.id) !== "idle") {
              left.push({ id: session.id, title, status: statusOf(session.id) })
              continue
            }
            await api.session.update({ sessionID: session.id, archived: true }, { signal }).then(
              () => archived.push({ id: session.id, title }),
              (error: Error) => left.push({ id: session.id, title, status: `archiving failed: ${error.message}` }),
            )
          }
          const gone = new Set(archived.map((session) => session.id))
          for (const worktree of worktrees) {
            worktree.sessions = (matched.get(worktree.directory) ?? []).filter((session) => !gone.has(session.id)).map((session) => ({
              id: session.id,
              title: session.title ?? "",
              status: statusOf(session.id),
            }))
          }
          // An archived session can still be open in a TUI, where a prompt would fail on its missing directory.
          const open = openSessions()
          if (open) {
            const found = await openDirectories(api, open, signal)
            if ("error" in found) {
              warnings.push(`Could not read every session a TUI has open, so every worktree is kept: ${found.error}`)
            } else {
              if (found.missing.length) warnings.push(`TUI tabs name sessions that no longer exist, ignored: ${found.missing.join(", ")}`)
              for (const worktree of worktrees) {
                worktree.open = found.directories.filter(([, directory]) => within(directory, worktree.directory)).map(([id]) => id)
              }
            }
          }
          // A TUI started in a worktree creates its new sessions there.
          const launched = tuiDirectories()
          if (launched) {
            for (const worktree of worktrees) {
              worktree.launched = [...launched].filter((directory) => within(directory, worktree.directory)).length
            }
          }

          const describeTree = (worktree: Worktree) => ({
            directory: worktree.directory,
            repository: basename(worktree.repository),
            branch: worktree.branch ?? null,
            ...(worktree.missing ? { missing: true } : {}),
            ...(worktree.changes.length ? { changes: worktree.changes.slice(0, 10) } : {}),
            ...(worktree.sessions.length ? { sessions: worktree.sessions } : {}),
            ...(worktree.open?.length ? { open_in_tui: worktree.open } : {}),
            keeps: keeps(worktree),
          })
          const closing = {
            ...(closedIDs.length ? { archived, left_unarchived: left } : {}),
            ...(notClosed.length ? { not_closed: notClosed.map((id) => `${id}: not a completed or deleted task, so nothing of it was archived`) } : {}),
          }
          if (input.prune !== true && !closedIDs.length) {
            return json({ worktrees: worktrees.map(describeTree), ...(warnings.length ? { warnings } : {}) })
          }

          const before = await freeBytes(places.work)
          const removed: { directory: string; branch: string | null; branch_deleted: boolean }[] = []
          const failed: { directory: string; error: string }[] = []
          const kept: Worktree[] = []
          for (const worktree of worktrees) {
            if (keeps(worktree).length) {
              kept.push(worktree)
              continue
            }
            await prune(places, worktree, signal).then(
              ({ branchDeleted }) => removed.push({ directory: worktree.directory, branch: worktree.branch ?? null, branch_deleted: branchDeleted }),
              (error: Error) => {
                failed.push({ directory: worktree.directory, error: error.message })
                kept.push(worktree)
              },
            )
          }
          const freed = Math.max(0, await freeBytes(places.work) - before)
          return json({
            ...closing,
            removed,
            freed_gb: Math.round(freed / 1e8) / 10,
            ...(failed.length ? { failed } : {}),
            kept: kept.map(describeTree),
            ...(warnings.length ? { warnings } : {}),
          })
        },
      })

      add({
        name: "pilot_wait",
        description: "Wait until one of the given sessions finishes, fails, or needs the user (approval or a question), then return their status and latest reply. Returns early when the user speaks again. Only when the user asked to wait or to chain work; on a call, otherwise use ios_voice_watch_session.",
        input: {
          type: "object",
          properties: {
            session_ids: { type: "array", items: sessionID, minItems: 1, maxItems: 10 },
            timeout_seconds: { type: "integer", minimum: 10, maximum: 900, description: "Default 300" },
          },
          required: ["session_ids"],
          additionalProperties: false,
        },
        execute: async (raw, context) => {
          const input = raw as Input
          const ids = [...new Set((Array.isArray(input.session_ids) ? input.session_ids : [])
            .filter((id): id is string => typeof id === "string" && id.trim() !== "").map((id) => id.trim()))]
          if (!ids.length) return json({ error: "session_ids required" })
          const api = await client()
          const started = Date.now()
          const ran = new Set<string>()
          let last: Row[] = []
          await context.progress({ status: `Waiting for ${ids.length === 1 ? "a session" : `${ids.length} sessions`}` })
          // This wait reports these sessions itself; the monitor's updates would repeat it.
          const release = monitor().wait(ids)

          const outcome = await waitUntil<string[]>({
            signal: context.signal,
            timeoutMs: integer(input, "timeout_seconds", 300, 900) * 1000,
            pollMs: 20_000,
            wakes: async (signal, wake) => {
              const types = [
                "session.idle", "session.execution.started", "session.execution.succeeded", "session.execution.failed",
                "session.execution.interrupted", "permission.asked", "form.created", "session.inbox.enqueued",
              ] as const
              for await (const event of api.event.subscribe({ types, signal })) {
                if (event.type === "server.connected") continue
                // Queued and not urgent: it waits for this turn to end rather than cut the wait short.
                const item = event.type === "session.inbox.enqueued" ? event.data.item : undefined
                if (item?.type === "synthetic" && item.payload.description === taskUpdateDescription) continue
                if (event.type !== "session.inbox.enqueued" || event.data.sessionID !== context.sessionID) wake()
                else wake(event.data.item.type === "user" ? "user_spoke" : "update")
              }
            },
            check: async () => {
              const state = await readState(api, context.signal, { limit: 0, include: ids })
              last = ids.flatMap((id) => rowFor(state, id) ?? [])
              const settled = ids.filter((id) => {
                const row = rowFor(state, id)
                if (row?.status === "running") ran.add(id)
                return settles(row?.status, {
                  idle: state.sessions.get(id)?.time.idle,
                  ran: ran.has(id),
                  started,
                  sent: sent.get(id),
                  now: Date.now(),
                })
              })
              return settled.length ? settled : undefined
            },
          }).finally(release)

          const now = Date.now()
          const sessions = await Promise.all(last.map(async (row) => ({
            ...describe(row, now),
            ...(outcome.type === "result" && outcome.result.includes(row.id) && row.status !== "running"
              ? { latest_reply: await latestReply(row.id, context.signal).catch(() => undefined) }
              : {}),
          })))
          const missing = ids.filter((id) => !last.some((row) => row.id === id))
          const reasons = {
            result: "a session changed",
            user_spoke: "the user spoke; answer them, and wait again only if they still want it",
            update: "a [Session update] about another session arrived; speak it, then call pilot_wait again",
            timeout: "timed out; the sessions are still working",
          }
          return json({
            stopped_because: reasons[outcome.type],
            waited_seconds: Math.round((now - started) / 1000),
            sessions,
            ...(missing.length ? { unknown_session_ids: missing } : {}),
          })
        },
      })
    })

    return async () => {
      sidebar().emitters.delete(emit)
      await rpc.dispose()
    }
  },
})
