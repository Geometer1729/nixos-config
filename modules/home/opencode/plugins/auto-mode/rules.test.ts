import assert from "node:assert/strict"
import test from "node:test"

import { lastMatch, matches, parseRules, type Rule, verdict } from "./rules.ts"

// The examples of https://opencode.ai/docs/permissions, which this copy of
// OpenCode's matcher must agree with.
test("wildcards match whole values like OpenCode's", () => {
  assert.equal(matches("packages/docs/*.mdx", "packages/docs/a/b.mdx"), true, "* crosses /")
  assert.equal(matches("packages/docs/*.mdx", "packages/docs/a.md"), false)
  assert.equal(matches("a?c", "abc"), true)
  assert.equal(matches("a?c", "abbc"), false)
  assert.equal(matches("git status", "git status --short"), false, "whole value")
  assert.equal(matches("ls*", "lsblk"), true)
  assert.equal(matches("a.b(c)", "a.b(c)"), true, "regex characters are literal")
  assert.equal(matches("a.b", "axb"), false)
})

test("a shell pattern ending in ' *' also matches the bare command", () => {
  assert.equal(matches("git status *", "git status", true), true)
  assert.equal(matches("git status *", "git status --short", true), true)
  assert.equal(matches("git status *", "git statusx", true), false)
  assert.equal(matches("git status *", "git status", false), false, "only for shell")
})

const rules: Rule[] = [
  { action: "shell", resource: "*", effect: "auto" },
  { action: "shell", resource: "git status *", effect: "allow" },
  { action: "shell", resource: "git reset --hard*", effect: "ask", reason: "discards uncommitted work" },
  { action: "shell", resource: "rm *secret*", effect: "deny" },
  { action: "edit", resource: "*", effect: "auto" },
  { action: "edit", resource: "/tmp/*", effect: "allow" },
  { action: "slack_*", resource: "*", effect: "ask", reason: "posts to Slack" },
]

test("the last matching rule wins", () => {
  assert.equal(lastMatch(rules, "shell", "git status")?.effect, "allow")
  assert.equal(lastMatch(rules, "shell", "cargo test")?.effect, "auto")
  assert.equal(lastMatch(rules, "shell", "git reset --hard HEAD")?.effect, "ask")
  assert.equal(lastMatch(rules, "edit", "/tmp/x")?.effect, "allow")
  assert.equal(lastMatch(rules, "slack_send", "*")?.effect, "ask", "actions match as wildcards too")
  assert.equal(lastMatch(rules, "read", "a.env"), undefined)
})

test("only asks whose every resource is auto go to auto mode", () => {
  assert.deepEqual(verdict(rules, "shell", ["git status", "cargo test"]), { kind: "auto", resources: ["cargo test"] })
  assert.deepEqual(verdict(rules, "shell", ["cargo test", "git reset --hard"]), { kind: "ask", reasons: ["discards uncommitted work"] })
  assert.deepEqual(verdict(rules, "slack_send", ["*"]), { kind: "ask", reasons: ["posts to Slack"] })
  assert.deepEqual(verdict(rules, "read", ["a.env"]), { kind: "ask", reasons: [] }, "OpenCode's own defaults stay asks")
  assert.deepEqual(verdict(rules, "shell", ["git status"]), { kind: "ask", reasons: [] },
    "an ask no rule here explains (an agent's own rules) stays an ask")
})

test("rules are validated", () => {
  assert.throws(() => parseRules(undefined))
  assert.throws(() => parseRules([{ action: "shell", resource: "*", effect: "maybe" }]))
  assert.deepEqual(parseRules([{ action: "shell", resource: "*", effect: "auto", reason: "r" }]),
    [{ action: "shell", resource: "*", effect: "auto", reason: "r" }])
})
