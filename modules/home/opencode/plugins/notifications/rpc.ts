import { Rpc } from "@opencode/plugin/rpc"

export interface Report {
  client: string
  sessions: string[]
  /** The TUI's launch directory, a path on the server's machine. */
  directory?: string
}

// A TUI attached from another machine can't reach the presence socket, so it
// reports the sessions it has open here instead, repeating it to stay counted.
export const Presence = Rpc.define({
  id: "notifications",
  methods: {
    report: {
      input: {
        type: "object",
        properties: {
          client: { type: "string" },
          sessions: { type: "array", items: { type: "string" } },
          directory: { type: "string" },
        },
        required: ["client", "sessions"],
        additionalProperties: false,
      },
      output: { type: "object", additionalProperties: false },
    },
  },
  events: {},
})
