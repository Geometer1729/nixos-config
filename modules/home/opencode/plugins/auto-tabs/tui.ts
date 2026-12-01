import { Plugin } from "@opencode/plugin/tui"

// Focuses new top-level sessions of this TUI's project: its launch directory,
// or any worktree of the same repository.
export default Plugin.define({
  id: "local.auto-tabs",
  setup(context) {
    const directory = context.data.location.default().directory
    let project: string | undefined
    void context.client.location.get({ location: { directory } })
      .then((info) => { project = info.project.id })
      .catch((error) => console.error("OpenCode auto-tabs:", error))
    return context.data.on("session.created", ({ data }) => {
      if (data.parentID) return
      if (data.location.directory !== directory && data.projectID !== project) return
      context.ui.tabs.focus(data.sessionID)
    })
  },
})
