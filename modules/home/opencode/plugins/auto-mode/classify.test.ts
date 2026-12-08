import assert from "node:assert/strict"
import test from "node:test"

import { parse, prompt } from "./classify.ts"

test("replies parse into allow or ask", () => {
  assert.deepEqual(parse(`{"effect":"allow","reason":""}`), { effect: "allow", reason: "" })
  assert.deepEqual(parse("Sure.\n{\"effect\":\"ask\",\"reason\":\"posts publicly\"}\n"), { effect: "ask", reason: "posts publicly" })
  assert.deepEqual(parse(`{"effect":"ask"}`), { effect: "ask", reason: "The classifier flagged this as risky" })
})

test("anything else is no decision, so the caller asks", () => {
  assert.equal(parse("allow"), undefined)
  assert.equal(parse(`{"effect":"deny","reason":"x"}`), undefined, "the model can't deny")
  assert.equal(parse(`{"effect":"allow"`), undefined)
  assert.equal(parse(""), undefined)
})

test("the prompt carries the action and the user's words", () => {
  const text = prompt({
    action: "shell",
    resources: ["rm -rf build"],
    all: ["cd /work", "rm -rf build"],
    approved: ["cd /work"],
    command: "cd /work && rm -rf build",
    directory: "/work",
    branch: "feature",
    intent: ["clean the build and rerun"],
    home: "/home/u",
  })
  assert.match(text, /Needs a decision:\n {2}rm -rf build/)
  assert.match(text, /Whole call:\n {2}cd \/work\n {2}rm -rf build/)
  assert.match(text, /Already approved \(don't judge or mention these\):\n {2}cd \/work/)
  assert.match(text, /Checked-out git branch: feature/)
  assert.match(text, /Command as written:\ncd \/work && rm -rf build\n/, "pipes and $(…) survive")
  assert.match(text, /<message 1>\nclean the build and rerun\n<\/message 1>/)
})

test("a read-only session gets the read-only policy", () => {
  const base = { action: "shell", resources: ["ls"], all: ["ls"], directory: "/work", intent: [], home: "/home/u" }
  assert.match(prompt({ ...base, readOnly: true }), /planning session: it may look but not change anything/)
  assert.doesNotMatch(prompt(base), /planning session/)
})
