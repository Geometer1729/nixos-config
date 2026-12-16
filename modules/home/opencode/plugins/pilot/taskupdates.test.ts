import assert from "node:assert/strict"
import { hostname } from "node:os"
import test from "node:test"

import type { OpenCodeClient } from "@opencode/client"

import { linkedSessions, type TaskRecord, taskChanges, taskUpdateText } from "./taskupdates.ts"

const task = (uuid: string, status: string, extra: Partial<TaskRecord> = {}): TaskRecord =>
  ({ uuid, status, description: `Task ${uuid}`, ...extra })

test("reports open tasks completed or deleted and new open tasks, nothing else", () => {
  const previous = new Map([
    ["done", "pending"], ["waited", "waiting"], ["same", "pending"], ["gone", "pending"], ["old", "completed"], ["dropped", "deleted"],
  ])
  const found = taskChanges(previous, [
    task("done", "completed"), task("waited", "completed"), task("same", "pending"), task("gone", "deleted"),
    task("old", "completed"), task("dropped", "deleted"), task("fresh", "pending"), task("quick", "completed"),
  ])
  assert.deepEqual(found.closed.map((item) => item.uuid), ["done", "waited", "gone"])
  assert.deepEqual(found.added.map((item) => item.uuid), ["fresh"])
})

test("daily routine tasks are never reported", () => {
  const found = taskChanges(new Map([["daily", "pending"]]), [
    task("daily", "completed", { routine: "stretch" }), task("tomorrow", "pending", { routine: "stretch" }),
  ])
  assert.deepEqual(found, { closed: [], added: [] })
})

test("the update says it is not from the user, lists both kinds and points at the skill", () => {
  const text = taskUpdateText({
    closed: [task("a", "completed", { project: "conf", opencode: "durin:ses_1" }), task("b", "deleted")],
    added: [
      task("c", "pending", { project: "bot_verification", linearidentifier: "BRD-204", tags: ["@work"] }),
      task("d", "pending", { tags: ["next", "agent"] }),
    ],
  })
  assert.match(text, /^\[Task update\] Not from the user/)
  assert.match(text, /Closed:\n- "Task a" \(conf, completed, sessions durin:ses_1\) \[a\]\n- "Task b" \(deleted, no session\) \[b\]/)
  assert.match(text, /New:\n- "Task c" \(bot_verification, BRD-204, inbox\) \[c\]\n- "Task d" \(next agent\) \[d\]/)
  assert.match(text, /"Task updates" section/)
  assert.doesNotMatch(taskUpdateText({ closed: [], added: [task("e", "pending")] }), /Closed:/)
})

test("a deleted linked session is not live; one that can't be read for another reason stays out", async () => {
  const host = hostname()
  const api = {
    session: {
      get: async ({ sessionID }: { sessionID: string }) => {
        if (sessionID === "ses_gone") throw Object.assign(new Error("Session not found"), { _tag: "SessionNotFoundError", sessionID })
        if (sessionID === "ses_down") throw new Error("connection refused")
        return { title: "Here", time: {} }
      },
    },
  } as unknown as OpenCodeClient
  const tasks = [task("t", "pending", { opencode: `${host}:ses_here ${host}:ses_gone ${host}:ses_down` })]
  const sessions = await linkedSessions(api, tasks, new AbortController().signal)
  assert.deepEqual(Object.fromEntries(sessions), {
    [`${host}:ses_here`]: { title: "Here", live: true },
    [`${host}:ses_gone`]: { live: false },
  })
})
