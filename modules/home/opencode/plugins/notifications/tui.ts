import { Plugin } from "@opencode/plugin/tui"
import { Service } from "@opencode/client/service"
import { randomUUID } from "node:crypto"
import { createEffect, createSignal, onCleanup } from "solid-js"

import { presenceClient, remoteReporter, socketPath } from "./presence.ts"
import { Presence } from "./rpc.ts"

// A wildcard-bound service is discovered at 0.0.0.0 but reports its interface addresses.
function sameService(serverURL: string, localURL: string): boolean {
  const local = new URL(localURL)
  if (local.hostname !== "0.0.0.0" && local.hostname !== "[::]") return serverURL === localURL
  const server = new URL(serverURL)
  return server.protocol === local.protocol && server.port === local.port
}

const report = (error: unknown) => console.error("OpenCode presence:", error)

export default Plugin.define({
  id: "local.notifications.presence",
  setup(context) {
    // Server-discovered TUI entrypoints do not inherit the server's options, so
    // this needs none: the server raises the window, this only opens the tab.
    if (!process.env.XDG_RUNTIME_DIR || !process.env.DBUS_SESSION_BUS_ADDRESS) return
    // The server's PID if it is this desktop's managed service (including after
    // its port/PID changes), else undefined: a TUI attached from another machine.
    const localServer = async () => {
      const options = { signal: AbortSignal.timeout(5000) }
      const [local, server] = await Promise.all([
        Service.discover(), context.client.server.info(options),
      ])
      return local && server.urls.some((url) => sameService(url, local.url)) ? server.pid : undefined
    }
    return context.ui.slot({
      append: "app",
      render() {
        // A TUI on the server's machine reports over the socket, which also
        // brings it clicks to focus; one on another machine reports over RPC.
        const client = presenceClient(async () => {
          const pid = await localServer()
          if (pid === undefined) throw new Error("Not the local service")
          return socketPath(pid)
        }, (sessionID) => {
          if (context.ui.tabs.enabled()) context.ui.tabs.focus(sessionID)
          else context.ui.router.navigate({ type: "session", sessionID })
        })
        const clientID = randomUUID()
        let failure = ""
        const remote = remoteReporter(async (sessions) => {
          try {
            if (await localServer() !== undefined) return
            await context.client.rpc(Presence).report({ client: clientID, sessions: [...sessions], directory })
            failure = ""
          } catch (error) {
            // A server without this plugin version, or unreachable: say so once.
            if (String(error) !== failure) report(error)
            failure = String(error)
          }
        })
        // Sessions of this project, in any worktree, can open here as tabs.
        const directory = context.data.location.default().directory
        const [project, setProject] = createSignal<string>()
        void context.client.location.get({ location: { directory } })
          .then((info) => setProject(info.project.id))
          .catch(report)
        createEffect(() => {
          const route = context.ui.router.current()
          const ids = context.ui.tabs.enabled() ? context.ui.tabs.list().map((tab) => tab.sessionID) : []
          if (route.type === "session" && route.sessionID !== "dummy") {
            ids.push(context.data.session.root(route.sessionID))
          }
          const id = project()
          client.update(ids, process.env.TMUX_PANE, { directory, ...(id === undefined ? {} : { project: id }) })
          remote.update(ids)
        })
        onCleanup(() => {
          void client.close()
          void remote.close()
        })
        return null
      },
    })
  },
})
