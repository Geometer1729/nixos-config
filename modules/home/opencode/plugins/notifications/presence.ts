import { createConnection, createServer } from "node:net"
import type { Socket } from "node:net"
import { join } from "node:path"
import { setTimeout as sleep } from "node:timers/promises"

export function socketPath(pid: number): string {
  if (!process.env.XDG_RUNTIME_DIR) throw new Error("XDG_RUNTIME_DIR is required for TUI presence")
  return join(process.env.XDG_RUNTIME_DIR, `opencode-notify-${pid}.sock`)
}

function messages(socket: Socket, receive: (message: unknown) => void) {
  let buffer = ""
  socket.setEncoding("utf8")
  socket.on("data", (chunk) => {
    buffer += chunk
    if (buffer.length > 65_536) return socket.destroy()
    let end: number
    while ((end = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, end)
      buffer = buffer.slice(end + 1)
      try {
        receive(JSON.parse(line))
      } catch {
        socket.destroy()
        return
      }
    }
  })
}

interface Location {
  directory?: string
  project?: string
}

interface Presence extends Location {
  sessions: readonly string[]
  pane: string
}

// The optional string fields of a message, or undefined if one isn't a string.
function location(message: object): Location | undefined {
  const result: Location = {}
  for (const key of ["directory", "project"] as const) {
    if (!(key in message)) continue
    const value = (message as Record<string, unknown>)[key]
    if (typeof value !== "string") return undefined
    result[key] = value
  }
  return result
}

function focusRequest(message: unknown): ({ session: string } & Location) | undefined {
  if (typeof message === "string" && message.startsWith("ses_")) return { session: message }
  if (message && typeof message === "object" && "session" in message && typeof message.session === "string"
    && message.session.startsWith("ses_")) {
    const where = location(message)
    return where && { session: message.session, ...where }
  }
  return undefined
}

// Objects report a TUI's tab inventory, tmux pane, launch directory and
// project. A session ID, or {session, directory, project}, requests focus: the
// TUI with that tab gets it, else the first TUI started in that directory (a
// repository's main checkout), else the first of that project (any of its
// worktrees), which opens it as a tab. The requester gets back whether any TUI
// took it, and `focus` gets that TUI's pane to raise its window. The server
// runs it because its plugin options are declared in opencode.json, while the
// TUI's come from cli.json, which OpenCode and Home Manager rewrite.
// EOF (including a killed TUI) removes its inventory.
export async function presenceServer(path: string, changed: () => void, focus: (pane: string) => void = () => undefined) {
  const clients = new Map<Socket, Presence>()
  // server.close() waits for every open connection, including ones that have
  // not reported yet. A connection missed here would stall the next generation.
  const sockets = new Set<Socket>()
  const server = createServer((socket) => {
    sockets.add(socket)
    messages(socket, (message) => {
      const request = focusRequest(message)
      if (request) {
        const entries = [...clients]
        const owner = entries.find(([, { sessions }]) => sessions.includes(request.session))?.[0]
          ?? (request.directory === undefined ? undefined
            : entries.find(([, { directory }]) => directory === request.directory)?.[0])
          ?? (request.project === undefined ? undefined
            : entries.find(([, { project }]) => project === request.project)?.[0])
        if (owner !== undefined) {
          focus(clients.get(owner)!.pane)
          owner.write(JSON.stringify(request.session) + "\n")
        }
        socket.end(JSON.stringify(owner !== undefined) + "\n")
      } else if (message && typeof message === "object" && "sessions" in message && "pane" in message
        && Array.isArray(message.sessions) && message.sessions.every((id) => typeof id === "string" && id.startsWith("ses_"))
        && typeof message.pane === "string" && location(message)) {
        clients.set(socket, { sessions: message.sessions, pane: message.pane, ...location(message) })
      } else {
        socket.destroy()
        return
      }
      changed()
    })
    socket.on("error", () => socket.destroy())
    socket.on("close", () => {
      sockets.delete(socket)
      clients.delete(socket)
      changed()
    })
  })
  await new Promise<void>((resolve, reject) => {
    server.once("error", reject)
    server.listen(path, () => { server.off("error", reject); resolve() })
  })
  return {
    sessions: () => {
      const panes = new Map<string, string>()
      // Match click routing: the first attached TUI owns the displayed workspace.
      for (const { sessions, pane } of clients.values()) {
        for (const id of sessions) if (!panes.has(id)) panes.set(id, pane)
      }
      return panes
    },
    /** Where each attached TUI was started. */
    directories: () => new Set([...clients.values()].flatMap(({ directory }) => directory === undefined ? [] : [directory])),
    close: () => new Promise<void>((resolve, reject) => {
      server.close((error) => error ? reject(error) : resolve())
      for (const socket of sockets) socket.destroy()
    }),
  }
}

// A TUI attached from another machine reports its tabs over plugin RPC instead
// of the socket, at least this often. With no connection whose close removes
// it, it stops counting once its reports stop: it quit, or its machine sleeps.
export const reportInterval = 30_000

export function remotePresence(changed: () => void, expiry = 3 * reportInterval) {
  const clients = new Map<string, { sessions: readonly string[]; directory?: string; timer: NodeJS.Timeout }>()
  return {
    report(client: string, ids: readonly string[], directory?: string) {
      const previous = clients.get(client)
      clearTimeout(previous?.timer)
      const sessions = [...new Set(ids.filter((id) => id.startsWith("ses_")))].sort()
      if (sessions.length === 0) clients.delete(client)
      else {
        const timer = setTimeout(() => {
          clients.delete(client)
          changed()
        }, expiry)
        timer.unref()
        clients.set(client, { sessions, ...(directory === undefined ? {} : { directory }), timer })
      }
      if (String(previous?.sessions ?? []) !== String(sessions)) changed()
    },
    sessions: () => new Set([...clients.values()].flatMap(({ sessions }) => sessions)),
    /** Where each reporting TUI was started (on this machine's server, so a path here). */
    directories: () => new Set([...clients.values()].flatMap(({ directory }) => directory === undefined ? [] : [directory])),
    close() {
      for (const { timer } of clients.values()) clearTimeout(timer)
      clients.clear()
    },
  }
}

// Sends the TUI's tabs on each change and every `interval`; closing reports none.
// `send` handles its own errors.
export function remoteReporter(send: (sessions: readonly string[]) => Promise<void>, interval = reportInterval) {
  let sessions: readonly string[] = []
  // Reports go out in order, each once the last has arrived.
  let reports = Promise.resolve()
  const flush = () => {
    const current = sessions
    reports = reports.then(() => send(current))
  }
  const timer = setInterval(flush, interval)
  timer.unref()
  return {
    update(ids: readonly string[]) {
      const next = [...new Set(ids)].sort()
      if (String(next) === String(sessions)) return
      sessions = next
      flush()
    },
    async close() {
      clearInterval(timer)
      sessions = []
      flush()
      await reports
    },
  }
}

export function presenceClient(path: () => Promise<string>, focus: (sessionID: string) => void = () => undefined) {
  const controller = new AbortController()
  let payload = '{"sessions":[],"pane":""}\n'
  let socket: Socket | undefined
  let connected = false
  const task = (async () => {
    while (!controller.signal.aborted) {
      try {
        const address = await path()
        if (controller.signal.aborted) break
        await new Promise<void>((resolve) => {
          socket = createConnection(address)
          // The server only routes a session here if this TUI has its tab or
          // shares its directory or project.
          messages(socket, (message) => {
            if (typeof message === "string" && message.startsWith("ses_")) focus(message)
          })
          socket.once("connect", () => { connected = true; socket!.write(payload) })
          socket.on("error", () => socket?.destroy())
          socket.once("close", () => { connected = false; resolve() })
        })
      } catch {
        // The server/plugin can be restarting. Resolve its address again.
      }
      await sleep(1000, undefined, { signal: controller.signal }).catch(() => undefined)
    }
  })()
  return {
    update(ids: readonly string[], pane = "", where: Location = {}) {
      const next = JSON.stringify({ sessions: [...new Set(ids)].sort(), pane, ...where }) + "\n"
      if (next === payload) return
      payload = next
      if (connected) socket!.write(payload)
    },
    async close() {
      controller.abort()
      socket?.destroy()
      await task
    },
  }
}
