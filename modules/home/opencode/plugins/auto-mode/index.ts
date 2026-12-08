import { Plugin } from "@opencode/plugin"
import { execFile } from "node:child_process"
import { appendFile, mkdir } from "node:fs/promises"
import { homedir } from "node:os"
import { dirname, isAbsolute, resolve } from "node:path"

import { type Decision, parse, prompt, type Request } from "./classify.ts"
import { parsePush, pushRisk, type Repository } from "./push.ts"
import { AutoMode, type State } from "./rpc.ts"
import { parseRules, verdict } from "./rules.ts"

// HACK: OpenCode has no auto permission mode, so this plugin adds one: OpenCode
// asks wherever permissions.nix says "auto" (Nix hands it "ask"), and this
// plugin answers those asks itself.
// Upstream: anomalyco/opencode#37564
// Remove when: an OpenCode release ships a classifier-backed auto permission mode (anomalyco/opencode#37564 closed as completed).
//
// Edits inside the session's directory are allowed, `git push` is judged by
// push.ts, and the rest goes to a fast model that allows or asks
// (classify.ts), never denies. Explicit "ask" rules still prompt, with their
// reason. Every decision is logged as JSONL for opencode-auto-log. On by
// default; in plan sessions it allows only read-only actions. /auto toggles it
// for a session and its subagents.

const report = (error: unknown) => console.error("OpenCode auto-mode:", error)

const stringOption = (value: unknown, name: string) => {
  if (typeof value !== "string" || value === "") throw new Error(`auto-mode needs the ${name} option`)
  return value
}

// "provider/model#variant"
const parseModel = (value: string) => {
  const [reference, variant] = value.split("#", 2)
  const slash = reference!.indexOf("/")
  if (slash <= 0) throw new Error(`auto-mode model ${value} is not provider/model`)
  return {
    providerID: reference!.slice(0, slash),
    id: reference!.slice(slash + 1),
    ...(variant ? { variant } : {}),
  }
}

const run = (file: string, args: readonly string[], cwd: string) =>
  new Promise<string | undefined>((done) => {
    execFile(file, args, { cwd, timeout: 5000 }, (error, stdout) => done(error ? undefined : stdout.trim()))
  })

const timeout = <T>(promise: Promise<T>, ms: number) =>
  new Promise<T>((done, fail) => {
    const timer = setTimeout(() => fail(new Error(`timed out after ${ms} ms`)), ms)
    promise.then((value) => {
      clearTimeout(timer)
      done(value)
    }, (error: unknown) => {
      clearTimeout(timer)
      fail(error)
    })
  })

interface SessionLike {
  readonly id: string
  readonly parentID?: string | null
  readonly agent?: string
  readonly location: { readonly directory: string }
}

export default Plugin.define({
  id: "local.auto-mode",
  async setup(ctx) {
    const rules = parseRules(ctx.options.rules)
    const model = parseModel(stringOption(ctx.options.model, "model"))
    const git = stringOption(ctx.options.git, "git")
    const log = stringOption(ctx.options.log, "log")
    const readOnlyAgents = new Set(Array.isArray(ctx.options.readOnlyAgents)
      ? ctx.options.readOnlyAgents.filter((agent): agent is string => typeof agent === "string")
      : ["plan"])
    const home = homedir()

    let logReady: Promise<unknown> | undefined
    const record = (entry: Record<string, unknown>) => {
      logReady ??= mkdir(dirname(log), { recursive: true })
      void logReady
        .then(() => appendFile(log, `${JSON.stringify({ time: new Date().toISOString(), ...entry })}\n`))
        .catch(report)
    }

    // The session and its ancestors, nearest first.
    const lineage = async (sessionID: string) => {
      const sessions: SessionLike[] = []
      let next: string | undefined = sessionID
      while (next && sessions.length < 16) {
        const session = await ctx.session.get({ sessionID: next }) as unknown as SessionLike
        sessions.push(session)
        next = session.parentID ?? undefined
      }
      return sessions
    }

    const toggleKey = (sessionID: string) => `session/${sessionID}`
    const stateOf = async (sessions: readonly SessionLike[], agent?: string): Promise<State> => {
      const readOnly = (agent !== undefined && readOnlyAgents.has(agent))
        || sessions.some((session) => session.agent && readOnlyAgents.has(session.agent))
      const on: State = readOnly ? { on: true, readOnly } : { on: true }
      for (const session of sessions) {
        const stored = await ctx.storage.get(toggleKey(session.id))
        if (typeof stored === "boolean") return stored ? on : { on: false, why: "toggled" }
      }
      return on
    }

    const rpc = await ctx.rpc.register(AutoMode, {
      state: async (input) => stateOf(await lineage((input as { sessionID: string }).sessionID)),
    })

    await ctx.command.transform((editor) => {
      editor.add({
        name: "auto",
        description: "Toggle auto mode (classifier-approved permissions) for this session and its subagents",
        execute: async ({ sessionID }) => {
          const sessions = await lineage(sessionID)
          const on = !(await stateOf(sessions)).on
          await ctx.storage.set(toggleKey(sessionID), on)
          record({ session: sessionID, toggle: on ? "on" : "off" })
          await rpc.events.emit("changed", { sessionID, on })
        },
      })
    })

    // Repeated calls (a test command run after every edit) skip the model.
    const allowed = new Set<string>()

    // The user's own words, the classifier's only notion of intent: tool
    // output and subagent prompts are written by agents, so they could carry
    // injected instructions.
    const intent = async (rootID: string) => {
      const messages = await ctx.session.context({ sessionID: rootID }) as unknown as readonly { type: string; text?: string }[]
      return messages
        .filter((message) => message.type === "user" && typeof message.text === "string" && message.text.trim() !== "")
        .slice(-4)
        .map((message) => message.text!)
    }

    // HACK: the permission check only carries a shell call's split-up simple
    // commands, not the pipes and $(…) between them, nor the directory it runs
    // in, so this reads the call as the agent wrote it from the session's messages.
    // Remove when: OpenCode's permission evaluate event carries the shell call's command and workdir.
    const shellCallOf = async (sessionID: string, source: { messageID: string; id: string } | undefined) => {
      if (!source) return {}
      const messages = await ctx.session.context({ sessionID }) as unknown as readonly {
        id: string
        content?: readonly { type: string; id?: string; state?: { input?: { command?: unknown; workdir?: unknown } } }[]
      }[]
      const input = messages.find((message) => message.id === source.messageID)?.content
        ?.find((each) => each.type === "tool" && each.id === source.id)?.state?.input
      return {
        ...(typeof input?.command === "string" ? { command: input.command } : {}),
        ...(typeof input?.workdir === "string" && input.workdir !== "" ? { workdir: input.workdir } : {}),
      }
    }

    // What push.ts needs to know about the repository a push runs in.
    const repository = async (cwd: string, remote: string | undefined): Promise<Repository> => {
      const name = remote && /^[\w.-]+$/.test(remote) ? remote : "origin"
      const [current, head, branches] = await Promise.all([
        run(git, ["branch", "--show-current"], cwd),
        run(git, ["symbolic-ref", "--short", `refs/remotes/${name}/HEAD`], cwd),
        run(git, ["for-each-ref", "--format=%(refname:short)", "refs/heads"], cwd),
      ])
      const local = new Set((branches ?? "").split("\n").filter((branch) => branch !== ""))
      return {
        current: current || undefined,
        defaultBranch: head?.startsWith(`${name}/`) ? head.slice(name.length + 1) : undefined,
        isBranch: (branch) => local.has(branch),
      }
    }

    const classify = async (request: Request): Promise<Decision | string> => {
      let failure = "no reply"
      for (let attempt = 0; attempt < 2; attempt++) {
        try {
          const output = await timeout(ctx.experimental.generate.text({ model, prompt: prompt(request) } as never), 15_000)
          const decision = parse((output as { text: string }).text)
          if (decision) return decision
          failure = `unparseable reply: ${(output as { text: string }).text.slice(0, 200)}`
        } catch (error) {
          failure = error instanceof Error ? error.message : String(error)
        }
      }
      return failure
    }

    await ctx.permission.hook("evaluate", async (event) => {
      const base = { session: event.sessionID, agent: event.agent, action: event.action }
      if (event.effect !== "ask") {
        // Only counted, for the approval rate.
        record({ ...base, effect: event.effect, by: "rule" })
        return
      }
      const started = Date.now()
      const decided = (by: string, extra: Record<string, unknown> = {}) =>
        record({ ...base, resources: event.resources, effect: event.effect, by, ms: Date.now() - started, ...(event.message ? { reason: event.message } : {}), ...extra })

      try {
        const rule = verdict(rules, event.action, event.resources)
        if (rule.kind === "ask") {
          if (rule.reasons.length > 0) event.message = rule.reasons.join("; ")
          return decided("rule")
        }

        const sessions = await lineage(event.sessionID)
        const session = sessions[0]!
        const root = sessions[sessions.length - 1]!
        const state = await stateOf(sessions, event.agent)
        if (!state.on) return decided(`off:${state.why}`)
        const call: { command?: string; workdir?: string } = event.action === "shell"
          ? await shellCallOf(event.sessionID, event.source as { messageID: string; id: string } | undefined).catch(() => ({}))
          : {}
        // Where it runs: the shell tool's workdir, else the session's directory.
        const directory = resolve(session.location.directory, call.workdir ?? ".")

        const readOnly = state.readOnly === true

        if (!readOnly && event.action === "edit" && rule.resources.every((resource) => !isAbsolute(resource))) {
          event.effect = "allow"
          return decided("inside")
        }

        let pending = rule.resources
        let branch: string | undefined
        if (event.action === "shell") {
          const moves = event.resources.some((resource) => /^(cd|pushd)(\s|$)/.test(resource))
          const rest: string[] = []
          for (const resource of pending) {
            const push = parsePush(resource)
            if (!push) {
              rest.push(resource)
              continue
            }
            if (readOnly) {
              event.message = "git push publishes, and this session is read-only (plan)"
              return decided("push")
            }
            if (push.risk) {
              event.message = `git push ${push.risk}`
              return decided("push")
            }
            if (moves) {
              rest.push(resource)
              continue
            }
            const risk = pushRisk(push, await repository(resolve(directory, push.directory ?? "."), push.remote))
            if (risk) {
              event.message = risk
              return decided("push")
            }
          }
          pending = rest
          if (pending.length === 0) {
            event.effect = "allow"
            return decided("push")
          }
          branch = await run(git, ["branch", "--show-current"], directory) || undefined
        }

        const key = JSON.stringify([root.id, readOnly, event.action, directory, pending])
        if (allowed.has(key)) {
          event.effect = "allow"
          return decided("cache")
        }

        const patch = event.metadata?.files
        const command = call.command
        const decision = await classify({
          ...(command ? { command } : {}),
          action: event.action,
          resources: pending,
          all: event.resources,
          approved: event.resources.filter((resource) => !pending.includes(resource)),
          directory,
          ...(branch ? { branch } : {}),
          ...(event.agent ? { agent: event.agent } : {}),
          ...(readOnly ? { readOnly } : {}),
          intent: await intent(root.id),
          ...(patch ? { detail: JSON.stringify(patch) } : {}),
          home,
        })
        if (typeof decision === "string") {
          event.message = "Auto mode couldn't get a decision from its classifier, so this needs you"
          return decided("classifier-failed", { error: decision })
        }
        if (decision.effect === "allow") {
          event.effect = "allow"
          allowed.add(key)
        } else {
          event.message = decision.reason
        }
        return decided("classifier", {
          ...(decision.effect === "allow" && decision.reason ? { note: decision.reason } : {}),
          ...(event.action === "shell" ? { written: command !== undefined } : {}),
        })
      } catch (error) {
        report(error)
        return decided("error", { error: error instanceof Error ? error.message : String(error) })
      }
    })

    return async () => {
      await rpc.dispose()
    }
  },
})
