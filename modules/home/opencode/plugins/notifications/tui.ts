import { Plugin } from "@opencode/plugin/tui"
import { Service } from "@opencode/client/service"
import { createEffect, createSignal, onCleanup } from "solid-js"

import { presenceClient, socketPath } from "./presence.ts"

// A wildcard-bound service is discovered at 0.0.0.0 but reports its interface addresses.
function sameService(serverURL: string, localURL: string): boolean {
  const local = new URL(localURL)
  if (local.hostname !== "0.0.0.0" && local.hostname !== "[::]") return serverURL === localURL
  const server = new URL(serverURL)
  return server.protocol === local.protocol && server.port === local.port
}

export default Plugin.define({
  id: "local.notifications.presence",
  setup(context) {
    // Server-discovered TUI entrypoints do not inherit the server's options, so
    // this needs none: the server raises the window, this only opens the tab.
    if (!process.env.XDG_RUNTIME_DIR || !process.env.DBUS_SESSION_BUS_ADDRESS) return
    return context.ui.slot({
      append: "app",
      render() {
        const client = presenceClient(async () => {
          const options = { signal: AbortSignal.timeout(5000) }
          const [local, server] = await Promise.all([
            Service.discover(), context.client.server.info(options),
          ])
          // Presence is for this desktop's managed service, including after its
          // port/PID changes. A TUI connected to a remote server is excluded.
          if (!local || !server.urls.some((url) => sameService(url, local.url))) throw new Error("Not the local service")
          return socketPath(server.pid)
        }, (sessionID) => {
          if (context.ui.tabs.enabled()) context.ui.tabs.focus(sessionID)
          else context.ui.router.navigate({ type: "session", sessionID })
        })
        // Sessions of this project, in any worktree, can open here as tabs.
        const directory = context.data.location.default().directory
        const [project, setProject] = createSignal<string>()
        void context.client.location.get({ location: { directory } })
          .then((info) => setProject(info.project.id))
          .catch((error) => console.error("OpenCode presence:", error))
        createEffect(() => {
          const route = context.ui.router.current()
          const ids = context.ui.tabs.enabled() ? context.ui.tabs.list().map((tab) => tab.sessionID) : []
          if (route.type === "session" && route.sessionID !== "dummy") {
            ids.push(context.data.session.root(route.sessionID))
          }
          const id = project()
          client.update(ids, process.env.TMUX_PANE, { directory, ...(id === undefined ? {} : { project: id }) })
        })
        onCleanup(() => { void client.close() })
        return null
      },
    })
  },
})
