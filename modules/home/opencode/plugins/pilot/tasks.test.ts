import assert from "node:assert/strict"
import test from "node:test"

import { group, parseTime, sidebarSummary, taskSummary, workHours, wrapName } from "./tasks.ts"

const zone = "America/New_York"
// Tuesday 2026-12-01, 15:00 in New York.
const tuesday = Date.UTC(2026, 11, 1, 20, 0, 0)
// Saturday 2026-12-05, 15:00 in New York.
const saturday = Date.UTC(2026, 11, 5, 20, 0, 0)

test("Taskwarrior times parse as UTC", () => {
  assert.equal(parseTime("20261201T200000Z"), tuesday)
  assert.equal(parseTime("yesterday"), undefined)
})

test("work hours are weekdays from 9 to 17 in the user's zone", () => {
  assert.equal(workHours(tuesday, zone), true)
  assert.equal(workHours(saturday, zone), false)
  assert.equal(workHours(Date.UTC(2026, 11, 1, 22, 30), zone), false) // 17:30
  assert.equal(workHours(Date.UTC(2026, 11, 1, 14, 0), zone), true) // 9:00
})

test("the summary leads with fresh startable work, work first during work hours, and counts the rest", () => {
  const reports = {
    startable: [
      { description: "Move Steam", project: "WorkCenter", urgency: 15, entry: "20261116T000000Z" },
      { description: "BRD-204: Log the probe header", project: "bot_verification", tags: ["@work"], urgency: 7, entry: "20261201T190000Z" },
      { description: "geomancer#614: old PR", tags: ["@work"], urgency: 9, entry: "20260101T000000Z" },
    ],
    agents: [{ description: "BRD-22: Meta", tags: ["@work"] }],
    waiting: [{ description: "A ready PR" }, { description: "Another" }],
    idle: [],
  }
  const weekday = taskSummary(reports, tuesday, zone)
  assert.match(weekday, /Startable, no session yet: 2\. First \(work hours: work first\): "BRD-204: Log the probe header" \(bot_verification, work\); "Move Steam" \(WorkCenter\)\./)
  assert.match(weekday, /In progress, with a session: 1\. "BRD-22: Meta" \(work\)\./)
  assert.match(weekday, /Waiting on others: 2\./)
  assert.match(weekday, /Over a month old, to re-examine rather than start: 1\./)
  assert.match(taskSummary(reports, saturday, zone), /First: "Move Steam" \(WorkCenter\); "BRD-204/)
  assert.match(taskSummary({ startable: [], agents: [], waiting: [], idle: [] }, tuesday, zone), /Startable, no session yet: 0\.\n/)
})

test("the sidebar groups tasks as work, conf or other, with +@work winning over the project", () => {
  assert.equal(group({ description: "a", project: "conf", tags: ["@work"] }), "work")
  assert.equal(group({ description: "b", project: "conf" }), "conf")
  assert.equal(group({ description: "c", project: "conf.boot" }), "conf")
  assert.equal(group({ description: "d", project: "config" }), "other")
  assert.equal(group({ description: "e" }), "other")
})

test("the sidebar lists each group's in-flight and fresh startable tasks, counting them all", () => {
  const reports = {
    startable: [
      { description: "Move Steam", project: "WorkCenter", urgency: 15, entry: "20261116T000000Z" },
      { description: "BRD-204:  Log the\nprobe header", tags: ["@work"], urgency: 7, entry: "20261201T190000Z" },
      { description: "flake: lock URLs", project: "conf", urgency: 9, entry: "20261125T000000Z" },
      { description: "old PR", tags: ["@work"], urgency: 20, entry: "20260101T000000Z" },
      { description: "BRD-210", tags: ["@work"], urgency: 8, entry: "20261201T190000Z" },
      { description: "BRD-211", tags: ["@work"], urgency: 1, entry: "20261201T190000Z" },
    ],
    agents: [
      { description: "durin resets", project: "conf" },
      { description: "BRD-215", tags: ["@work"] },
      { description: "BRD-209", tags: ["@work"] },
      { description: "sidebar", project: "conf" },
      { description: "BRD-206", tags: ["@work"] },
      { description: "BRD-207", tags: ["@work"] },
    ],
  }
  assert.deepEqual(sidebarSummary(reports, tuesday, zone), {
    groups: [
      {
        group: "work",
        inFlight: { count: 4, names: ["BRD-215", "BRD-209"] },
        paused: 0,
        startable: { count: 4, names: ["BRD-210", "BRD-204: Log the probe header"] },
      },
      {
        group: "conf",
        inFlight: { count: 2, names: ["durin resets", "sidebar"] },
        paused: 0,
        startable: { count: 1, names: ["flake: lock URLs"] },
      },
      { group: "other", inFlight: { count: 0, names: [] }, paused: 0, startable: { count: 1, names: ["Move Steam"] } },
    ],
    idle: { count: 0, names: [] },
  })
})

test("the sidebar lists Brian's own tasks for while agents work, in the report's order", () => {
  const idle = [
    { description: "mail back\nwedding thank yous", urgency: 9 },
    { description: "shred junk mail", urgency: 6 },
    { description: "water plants", urgency: 2 },
    { description: "fold laundry", urgency: 1 },
  ]
  assert.deepEqual(sidebarSummary({ startable: [], agents: [], idle }, tuesday, zone).idle,
    { count: 4, names: ["mail back wedding thank yous", "shred junk mail"] })
  assert.deepEqual(sidebarSummary({ startable: [], agents: [], idle: idle.slice(0, 3) }, tuesday, zone).idle,
    { count: 3, names: ["mail back wedding thank yous", "shred junk mail", "water plants"] })
})

test("the sidebar names the last task instead of saying one more, an older one if it must", () => {
  const reports = {
    startable: [
      { description: "old", tags: ["@work"], urgency: 20, entry: "20260101T000000Z" },
      { description: "low", tags: ["@work"], urgency: 1, entry: "20261201T000000Z" },
      { description: "high", tags: ["@work"], urgency: 9, entry: "20261201T000000Z" },
    ],
    agents: [{ description: "a", project: "conf" }, { description: "b", project: "conf" }, { description: "c", project: "conf" }],
  }
  const [work, conf] = sidebarSummary(reports, tuesday, zone).groups
  assert.deepEqual(work?.startable, { count: 3, names: ["high", "low", "old"] })
  assert.deepEqual(conf?.inFlight, { count: 3, names: ["a", "b", "c"] })
})

test("in flight counts live sessions by title; tasks whose sessions are all closed and idle are paused", () => {
  const reports = {
    startable: [],
    agents: [
      { description: "BRD-225", tags: ["@work"], opencode: "durin:vercel" },
      { description: "BRD-226", tags: ["@work"], opencode: "durin:vercel" },
      { description: "BRD-215", tags: ["@work"], opencode: "durin:closed durin:bytespider" },
      { description: "Post-quantum", tags: ["@work"], opencode: "durin:quantum" },
      { description: "Bot verification", tags: ["@work"], opencode: "durin:gone" },
      { description: "durin resets", project: "conf", opencode: "gimli:elsewhere" },
      { description: "sidebar", project: "conf", opencode: "durin:sidebar" },
      { description: "sidebar follow-up", tags: ["@work"], opencode: "durin:sidebar" },
    ],
  }
  const sessions = new Map([
    ["durin:vercel", { title: "BRD-223: Vercel connector", live: true }],
    ["durin:closed", { title: "Old BRD-215 attempt", live: false }],
    ["durin:bytespider", { title: "BRD-215: Find a way", live: true }],
    ["durin:quantum", { title: "Post-quantum migration", live: false }],
    ["durin:gone", { live: false }],
    ["durin:sidebar", { live: true }],
  ])
  const [work, conf] = sidebarSummary(reports, tuesday, zone, sessions, 5).groups
  // The sidebar session holds a work task too, so it counts as work, named by its first task.
  assert.deepEqual(work?.inFlight, { count: 3, names: ["BRD-223: Vercel connector", "BRD-215: Find a way", "sidebar"] })
  assert.equal(work?.paused, 2)
  // Another host's session is taken as live: only a known closed one pauses.
  assert.deepEqual(conf?.inFlight, { count: 1, names: ["durin resets"] })
  assert.equal(conf?.paused, 0)
})

test("sidebar names wrap at words onto two lines, the second cut at its end", () => {
  assert.deepEqual(wrapName("pilot plugin: show task status", 40), ["pilot plugin: show task status"])
  assert.deepEqual(wrapName("pilot plugin: show task status in the TUI sidebar", 20), ["pilot plugin: show", "task status in the…"])
  assert.deepEqual(wrapName("pilot plugin: show task status", 18), ["pilot plugin: show", "task status"])
  assert.deepEqual(wrapName("geosurge-ai/grim-monolith#4838: Connect", 12), ["geosurge-ai/", "grim-monoli…"])
  assert.deepEqual(wrapName("anything", 0), ["anything"])
})
