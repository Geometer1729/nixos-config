import { Rpc } from "@opencode/plugin/rpc"

import type { SidebarTasks } from "./tasks.ts"

export interface Tasks {
  /** Absent until the shared service's task watcher has read the reports once. */
  summary?: SidebarTasks
}

const list = {
  type: "object",
  properties: {
    count: { type: "integer" },
    names: { type: "array", items: { type: "string" } },
  },
  required: ["count", "names"],
  additionalProperties: false,
} as const
const tasks = {
  type: "object",
  properties: {
    summary: {
      type: "object",
      properties: {
        groups: {
          type: "array",
          items: {
            type: "object",
            properties: { group: { type: "string" }, inFlight: list, paused: { type: "integer" }, startable: list },
            required: ["group", "inFlight", "paused", "startable"],
            additionalProperties: false,
          },
        },
        idle: list,
      },
      required: ["groups", "idle"],
      additionalProperties: false,
    },
  },
  additionalProperties: false,
} as const

// The TUI sidebar's Tasks section asks the server for the summary, since a TUI
// attached from another machine can't read this machine's Taskwarrior, then
// follows the event the task watcher sends when it changes.
export const Pilot = Rpc.define({
  id: "pilot",
  methods: {
    tasks: { input: { type: "object", additionalProperties: false }, output: tasks },
  },
  events: {
    tasks: { schema: tasks },
  },
})
