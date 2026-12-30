import { Plugin } from "@opencode/plugin/tui"
import { jsx } from "@opentui/solid/jsx-runtime"
import { createSignal } from "solid-js"

import { Pilot, type Tasks } from "./rpc.ts"
import { type GroupTasks, preview, type SidebarTasks, type TaskList, wrapName } from "./tasks.ts"

const report = (error: unknown) => console.error("OpenCode pilot sidebar:", error)

/** Stored before `closed` and `expanded` existed as just `{ open }`, so those may be missing. */
interface View {
  open: boolean
  /** Sections folded to their header: a group, or "idle" for while you wait. */
  closed?: string[]
  /** Lists showing every name instead of their preview, as `<section>.<list>`. */
  expanded?: string[]
}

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
    const [view, setView] = context.storage.store<View>("view", { initial: { open: true } })
    const has = (key: "closed" | "expanded", item: string) => view[key]?.includes(item) ?? false
    const toggle = (key: "closed" | "expanded", item: string) => () => void setView((draft) => {
      const items = draft[key] ?? []
      draft[key] = items.includes(item) ? items.filter((each) => each !== item) : [...items, item]
    }).catch(report)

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
    const total = (groups: GroupTasks[], kind: "inFlight" | "paused" | "startable") =>
      groups.reduce((sum, each) => sum + each[kind].length, 0)
    const counts = (parts: [number, string][]) =>
      parts.filter(([count]) => count > 0).map(([count, what]) => `${count} ${what}`).join(", ")
    // A header that folds what is under it: its arrow, its name in bold, and
    // while folded a note of what it holds, wrapped rather than cut at its end.
    const header = (name: string, open: boolean, note: string, onMouseDown: () => void) => jsx("box", {
      flexDirection: "row",
      gap: 1,
      minWidth: 0,
      onMouseDown,
      children: [
        text(open ? "\u25BC" : "\u25B6", theme.text.base, { flexShrink: 0 }),
        jsx("text", {
          fg: theme.text.base,
          wrapMode: "word",
          flexGrow: 1,
          flexShrink: 1,
          minWidth: 0,
          children: [
            jsx("b", { children: name }),
            ...(open ? [] : [jsx("span", { style: { fg: theme.text.muted }, children: ` (${note})` })]),
          ],
        }),
      ],
    })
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
    // A non-empty list: its title and count, then its first names and how many
    // more, or, expanded, every name and a line to fold them back. Clicking the
    // title or that line toggles; `key` keeps the choice.
    const list = (key: string, title: string, names: TaskList) => {
      if (names.length === 0) return []
      const short = preview(names)
      const shown = has("expanded", key) ? names : short
      const foldable = short.length < names.length
      const onMouseDown = toggle("expanded", key)
      return [
        jsx("box", { paddingLeft: 1, ...(foldable ? { onMouseDown } : {}), children: text(`${title} ${names.length}`, theme.text.muted) }),
        ...shown.map(bullet),
        ...(foldable ? [jsx("box", {
          paddingLeft: 2,
          onMouseDown,
          children: text(shown.length < names.length ? `+${names.length - shown.length} more` : "show less", theme.text.muted),
        })] : []),
      ]
    }
    // Each group with tasks: its header, then unless folded its sessions in flight,
    // its paused tasks (sessions closed and idle: resume, unlink or close them), its startable tasks.
    const group = ({ group: name, inFlight, paused, startable }: GroupTasks) => {
      if (inFlight.length + paused.length + startable.length === 0) return []
      const open = !has("closed", name)
      return [
        header(name, open, counts([[inFlight.length, "in flight"], [paused.length, "paused"], [startable.length, "startable"]]),
          toggle("closed", name)),
        ...(open ? [
          ...list(`${name}.inFlight`, "in flight", inFlight),
          ...list(`${name}.paused`, "paused", paused),
          ...list(`${name}.startable`, "startable", startable),
        ] : []),
      ]
    }

    // Rebuilt whole when the summary or the view changes: it is small and changes rarely.
    const render = () => {
      const current = summary()
      if (!current) return null
      const open = view.open
      const idleOpen = !has("closed", "idle")
      const paused = total(current.groups, "paused")
      return jsx("box", {
        children: [
          header("Tasks", open,
            `${total(current.groups, "inFlight")} in flight${paused > 0 ? `, ${paused} paused` : ""}, ${total(current.groups, "startable")} startable`
              + `${current.idle.length > 0 ? `, ${current.idle.length} for you` : ""}`,
            () => void setView((draft) => { draft.open = !draft.open }).catch(report)),
          ...(open ? current.groups.flatMap(group) : []),
          // Brian's own tasks away from the computer, for while agents work.
          ...(open && current.idle.length > 0 ? [
            header("while you wait", idleOpen, `${current.idle.length} for you`, toggle("closed", "idle")),
            ...(idleOpen ? list("idle.yours", "yours", current.idle) : []),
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
