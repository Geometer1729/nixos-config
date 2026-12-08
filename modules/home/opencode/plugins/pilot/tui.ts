import { Plugin } from "@opencode/plugin/tui"
import { jsx } from "@opentui/solid/jsx-runtime"
import { createSignal } from "solid-js"

import { Pilot, type Tasks } from "./rpc.ts"
import { type GroupTasks, type SidebarTasks, type TaskList, wrapName } from "./tasks.ts"

const report = (error: unknown) => console.error("OpenCode pilot sidebar:", error)

// The Tasks section of the session sidebar, after OpenCode's own sections
// (context, limit, MCP, and todos when a session has them). The server owns the
// summary: a TUI attached from another machine has no Taskwarrior of its own.
export default Plugin.define({
  id: "local.pilot.tui",
  setup(context) {
    const theme = context.theme
    // The client changes when the server restarts.
    const pilot = () => context.client.rpc(Pilot)
    const [summary, setSummary] = createSignal<SidebarTasks>()
    const [view, setView] = context.storage.store("view", { initial: { open: true } })

    const unsubscribe = pilot().events.on("tasks", (event) => {
      setSummary((event.data as Tasks).summary)
    })
    void pilot().tasks({})
      .then((output) => {
        const loaded = (output as Tasks).summary
        // An event may have arrived first; it is newer.
        if (loaded && summary() === undefined) setSummary(loaded)
      })
      .catch(report)

    const text = (content: string, fg = theme.text.base, extra: Record<string, unknown> = {}) =>
      jsx("text", { fg, wrapMode: "none", ...extra, children: content })
    const total = (groups: GroupTasks[], kind: "inFlight" | "startable") =>
      groups.reduce((sum, each) => sum + each[kind].count, 0)
    // HACK: OpenTUI's truncate cuts the middle out, but a task is known by how
    // its name starts, so wrap it to the section's measured width and cut the
    // end (wrapName in tasks.ts).
    // Remove when: @opentui/core text can truncate at the end (0.8.4 has only a boolean truncate).
    const [width, setWidth] = createSignal(0)
    const bullet = (name: string) => jsx("box", {
      flexDirection: "row",
      gap: 1,
      minWidth: 0,
      paddingLeft: 2,
      children: [
        text("•", theme.text.muted, { flexShrink: 0 }),
        jsx("box", {
          flexGrow: 1,
          flexShrink: 1,
          minWidth: 0,
          // The padding, the bullet and the gap take 4 columns.
          children: wrapName(name, width() - 4).map((line) => text(line)),
        }),
      ],
    })
    // A non-empty list: its title and count, its first names, how many more.
    const list = (title: string, tasks: TaskList) => tasks.count === 0 ? [] : [
      text(`${title} ${tasks.count}`, theme.text.muted, { paddingLeft: 1 }),
      ...tasks.names.map(bullet),
      ...(tasks.count > tasks.names.length
        ? [text(`+${tasks.count - tasks.names.length} more`, theme.text.muted, { paddingLeft: 2 })]
        : []),
    ]
    // Each group with tasks: its name, its sessions in flight, its paused tasks
    // (sessions closed and idle: resume, unlink or close them), its startable tasks.
    const group = (tasks: GroupTasks) => tasks.inFlight.count + tasks.paused + tasks.startable.count === 0 ? [] : [
      jsx("text", { fg: theme.text.base, wrapMode: "none", children: jsx("b", { children: tasks.group }) }),
      ...list("in flight", tasks.inFlight),
      ...(tasks.paused > 0 ? [text(`paused ${tasks.paused}`, theme.text.muted, { paddingLeft: 1 })] : []),
      ...list("startable", tasks.startable),
    ]

    // Rebuilt whole when the summary or the open state changes: it is small and changes rarely.
    const render = () => {
      const current = summary()
      if (!current) return null
      const open = view.open
      return jsx("box", {
        children: [
          jsx("box", {
            flexDirection: "row",
            gap: 1,
            onMouseDown: () => void setView((draft) => { draft.open = !draft.open }).catch(report),
            children: [
              text(open ? "\u25BC" : "\u25B6"),
              jsx("text", {
                fg: theme.text.base,
                wrapMode: "none",
                children: [
                  jsx("b", { children: "Tasks" }),
                  ...(open ? [] : [jsx("span", {
                    style: { fg: theme.text.muted },
                    children: ` (${total(current.groups, "inFlight")} in flight, ${total(current.groups, "startable")} startable`
                      + `${current.idle.count > 0 ? `, ${current.idle.count} for you` : ""})`,
                  })]),
                ],
              }),
            ],
          }),
          ...(open ? current.groups.flatMap(group) : []),
          // Brian's own tasks away from the computer, for while agents work.
          ...(open && current.idle.count > 0 ? [
            jsx("text", { fg: theme.text.base, wrapMode: "none", children: jsx("b", { children: "while you wait" }) }),
            ...list("yours", current.idle),
          ] : []),
        ],
      })
    }

    const removeSlot = context.ui.slot({
      append: "sidebar.content",
      render: () => jsx("box", {
        onSizeChange(this: { width: number }) {
          setWidth(this.width)
        },
        children: render,
      }),
    })
    return () => {
      removeSlot()
      unsubscribe()
    }
  },
})
