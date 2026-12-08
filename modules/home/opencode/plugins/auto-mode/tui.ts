import { Plugin } from "@opencode/plugin/tui"
import { jsx } from "@opentui/solid/jsx-runtime"
import { createEffect, createSignal } from "solid-js"

import { AutoMode, type State } from "./rpc.ts"

const report = (error: unknown) => console.error("OpenCode auto-mode footer:", error)

// The prompt footer shows whether the session's permission asks go to the
// auto-mode classifier ("auto mode") or to you ("manual"), and /auto toasts the change.
export default Plugin.define({
  id: "local.auto-mode.tui",
  setup(context) {
    const theme = context.theme
    // The client changes when the server restarts.
    const autoMode = () => context.client.rpc(AutoMode)
    const [states, setStates] = createSignal<ReadonlyMap<string, State>>(new Map())
    const remember = (sessionID: string, state: State) =>
      setStates((current) => new Map(current).set(sessionID, state))
    const load = (sessionID: string) => {
      void autoMode().state({ sessionID })
        .then((state) => remember(sessionID, state as State))
        .catch(report)
    }

    const unsubscribe = autoMode().events.on("changed", (event) => {
      const { sessionID, on } = event.data as { sessionID: string; on: boolean }
      // Subagents inherit the change; reload whatever is cached.
      for (const known of states().keys()) if (known !== sessionID) load(known)
      remember(sessionID, on ? { on } : { on, why: "toggled" })
      // A plan session turning back on is read-only again: ask which.
      if (on) load(sessionID)
      context.ui.toast.show({
        message: on ? "Auto mode on: the classifier answers permission asks" : "Auto mode off: every ask comes to you",
        variant: on ? "success" : "warning",
      })
    })

    // HACK: OpenCode's permission prompt (2.4.1 on) shows only the command, not
    // the request's message, so the risk auto mode names goes in a toast. For a
    // session that isn't open, the toast offers to open it.
    // Upstream: anomalyco/opencode#67437
    // Remove when: the deployed OpenCode includes a fix for anomalyco/opencode#67437 (the prompt shows the message the evaluate hook set).
    const unsubscribeAsked = context.data.on("permission.asked", ({ data }) => {
      const { message, sessionID } = data as { message?: string; sessionID: string }
      if (!message) return
      context.ui.toast.show({ title: "Approval needed", message, variant: "warning", duration: 30_000, sessionID })
    })

    const Footer = (input: { sessionID?: string }) => {
      createEffect(() => {
        if (input.sessionID) load(input.sessionID)
      })
      return () => {
        const state = input.sessionID ? states().get(input.sessionID) : undefined
        if (!state) return null
        return jsx("text", {
          fg: state.on ? theme.text.muted : theme.status?.warning ?? theme.text.base,
          wrapMode: "none",
          // Not "auto": the TUI's own auto-accept setting shows that.
          children: state.on ? state.readOnly ? "auto mode (read-only)" : "auto mode" : "manual",
        })
      }
    }
    const removeSlot = context.ui.slot({
      append: "prompt.footer.status",
      render: (input) => jsx(Footer, input),
    })
    return () => {
      removeSlot()
      unsubscribe()
      unsubscribeAsked()
    }
  },
})
