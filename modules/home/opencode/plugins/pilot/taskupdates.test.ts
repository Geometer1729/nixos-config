import assert from "node:assert/strict"
import test from "node:test"

import { type TaskRecord, taskChanges, taskUpdateText } from "./taskupdates.ts"

const task = (uuid: string, status: string, extra: Partial<TaskRecord> = {}): TaskRecord =>
  ({ uuid, status, description: `Task ${uuid}`, ...extra })

test("reports open tasks completed and new open tasks, nothing else", () => {
  const previous = new Map([["done", "pending"], ["waited", "waiting"], ["same", "pending"], ["gone", "pending"], ["old", "completed"]])
  const found = taskChanges(previous, [
    task("done", "completed"), task("waited", "completed"), task("same", "pending"), task("gone", "deleted"),
    task("old", "completed"), task("fresh", "pending"), task("quick", "completed"),
  ])
  assert.deepEqual(found.completed.map((item) => item.uuid), ["done", "waited"])
  assert.deepEqual(found.added.map((item) => item.uuid), ["fresh"])
})

test("daily routine tasks are never reported", () => {
  const found = taskChanges(new Map([["daily", "pending"]]), [
    task("daily", "completed", { routine: "stretch" }), task("tomorrow", "pending", { routine: "stretch" }),
  ])
  assert.deepEqual(found, { completed: [], added: [] })
})

test("the update says it is not from the user, lists both kinds and points at the skill", () => {
  const text = taskUpdateText({
    completed: [task("a", "completed", { project: "conf", opencode: "durin:ses_1" }), task("b", "completed")],
    added: [
      task("c", "pending", { project: "bot_verification", linearidentifier: "BRD-204", tags: ["@work"] }),
      task("d", "pending", { tags: ["next", "agent"] }),
    ],
  })
  assert.match(text, /^\[Task update\] Not from the user/)
  assert.match(text, /Completed:\n- "Task a" \(conf, sessions durin:ses_1\) \[a\]\n- "Task b" \(no session\) \[b\]/)
  assert.match(text, /New:\n- "Task c" \(bot_verification, BRD-204, inbox\) \[c\]\n- "Task d" \(next agent\) \[d\]/)
  assert.match(text, /"Task updates" section/)
  assert.doesNotMatch(taskUpdateText({ completed: [], added: [task("e", "pending")] }), /Completed:/)
})
