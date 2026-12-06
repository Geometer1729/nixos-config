import { Rpc } from "@opencode/plugin/rpc"

export interface State {
  readonly on: boolean
  /** Why it's off: "plan" for plan sessions, "toggled" after /auto. */
  readonly why?: string
}

const state = {
  type: "object",
  properties: { on: { type: "boolean" }, why: { type: "string" } },
  required: ["on"],
  additionalProperties: false,
} as const

// The prompt footer (tui.ts) shows each session's mode and follows /auto.
export const AutoMode = Rpc.define({
  id: "auto-mode",
  methods: {
    state: {
      input: {
        type: "object",
        properties: { sessionID: { type: "string" } },
        required: ["sessionID"],
        additionalProperties: false,
      },
      output: state,
    },
  },
  events: {
    changed: {
      schema: {
        type: "object",
        properties: { sessionID: { type: "string" }, on: { type: "boolean" } },
        required: ["sessionID", "on"],
        additionalProperties: false,
      },
    },
  },
})
