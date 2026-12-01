import { Plugin } from "@opencode/plugin/tui"
import { execFile, execFileSync } from "node:child_process"
import { createEffect } from "solid-js"

// The plugin generation that owns the tag; a reload sets up the next one
// before or after disposing the last, and only the owner may clear it.
const host = globalThis as typeof globalThis & { __confTmuxDir?: symbol }

// Tags this TUI's tmux pane with its focused tab's directory (the launch
// directory on the home screen) as @opencode_dir. The tmux bindings open new
// panes, windows and popups from its window there (modules/home/tmux). A pane
// option dies with its pane; quitting the TUI clears it for the shell left behind.
export default Plugin.define({
  id: "local.tmux-dir",
  setup(context) {
    const pane = process.env.TMUX_PANE
    const tmux = context.options.tmux
    if (!pane || typeof tmux !== "string") return
    const generation = Symbol()
    host.__confTmuxDir = generation
    const dispose = context.ui.slot({
      append: "app",
      render() {
        let tagged: string | undefined
        createEffect(() => {
          const route = context.ui.router.current()
          const session = route.type === "session" && route.sessionID !== "dummy"
            ? context.data.session.get(context.data.session.root(route.sessionID))
            : undefined
          const directory = session?.location.directory ?? context.data.location.default().directory
          if (directory === tagged) return
          tagged = directory
          execFile(tmux, ["set-option", "-p", "-t", pane, "@opencode_dir", directory], { timeout: 5000 }, (error) => {
            if (error) console.error("OpenCode tmux-dir:", error)
          })
        })
        return null
      },
    })
    return () => {
      dispose()
      if (host.__confTmuxDir !== generation) return
      delete host.__confTmuxDir
      try {
        execFileSync(tmux, ["set-option", "-pu", "-t", pane, "@opencode_dir"], { stdio: "ignore", timeout: 2000 })
      } catch {
        // The pane, or the tmux server, is already gone.
      }
    }
  },
})
