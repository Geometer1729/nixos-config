import assert from "node:assert/strict"
import { test } from "node:test"

import { Speaker } from "./speaker.ts"

// Records what is prepared, plays, and is freed; finish() ends the current
// message as the player would. TUIs "t" and "u" report what they show.
function fixture() {
  const prepared: string[] = []
  const played: string[] = []
  const stopped: string[] = []
  const discarded: string[] = []
  const speaking: (string | undefined)[] = []
  let finish = () => {}
  const speaker = new Speaker((text) => {
    prepared.push(text)
    return {
      play: () => {
        played.push(text)
        let resolve = () => {}
        const done = new Promise<void>((settle) => (resolve = settle))
        finish = resolve
        return {
          done,
          stop: () => {
            stopped.push(text)
            resolve()
          },
        }
      },
      discard: () => discarded.push(text),
    }
  }, (sessionID) => speaking.push(sessionID))
  const tick = () => new Promise((resolve) => setImmediate(resolve))
  return {
    speaker, prepared, played, stopped, discarded, speaking,
    finish: async () => (finish(), await tick()),
    tick,
  }
}

test("plays at once in the viewed session", () => {
  const { speaker, played } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "done", "replace")
  assert.deepEqual(played, ["done"])
})

test("prepares a message before its session is viewed", () => {
  const { speaker, prepared, played } = fixture()
  speaker.add("a", "waiting", "replace")
  assert.deepEqual(prepared, ["waiting"])
  assert.deepEqual(played, [])
})

test("holds another session's message until it is viewed", () => {
  const { speaker, played } = fixture()
  speaker.view("t", "a")
  speaker.add("b", "waiting", "replace")
  assert.deepEqual(played, [])
  speaker.view("t", "b")
  assert.deepEqual(played, ["waiting"])
})

test("stays silent while no terminal is focused", () => {
  const { speaker, played } = fixture()
  speaker.add("a", "waiting", "replace")
  speaker.view("t", undefined)
  assert.deepEqual(played, [])
})

test("plays in whichever TUI is viewing the session", () => {
  const { speaker, played } = fixture()
  speaker.view("t", "a")
  speaker.add("b", "for b", "replace")
  speaker.view("u", "b")
  assert.deepEqual(played, ["for b"])
})

test("focus moving between TUIs works with reports in either order", () => {
  const { speaker, played, stopped } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "for a", "replace")
  // u reports its focus before t reports losing it.
  speaker.view("u", "b")
  speaker.view("t", undefined)
  speaker.add("b", "for b", "replace")
  assert.deepEqual(stopped, ["for a"])
  assert.deepEqual(played, ["for a", "for b"])
})

test("another TUI losing focus leaves the viewer alone", () => {
  const { speaker, played } = fixture()
  speaker.view("t", "a")
  speaker.view("u", undefined)
  speaker.add("a", "done", "replace")
  assert.deepEqual(played, ["done"])
})

test("replace keeps only the newest waiting message", () => {
  const { speaker, played, discarded } = fixture()
  speaker.add("a", "old", "replace")
  speaker.add("a", "new", "replace")
  assert.deepEqual(discarded, ["old"])
  speaker.view("t", "a")
  assert.deepEqual(played, ["new"])
})

test("queue plays every waiting message in order", async () => {
  const { speaker, played, finish } = fixture()
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  speaker.view("t", "a")
  await finish()
  assert.deepEqual(played, ["one", "two"])
})

test("frees a heard message once the next one is heard", async () => {
  const { speaker, discarded, finish } = fixture()
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  speaker.view("t", "a")
  await finish()
  assert.deepEqual(discarded, [])
  await finish()
  assert.deepEqual(discarded, ["one"])
})

test("replace cuts off the session's current message", () => {
  const { speaker, played, stopped } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "starting", "replace")
  speaker.add("a", "failed", "replace")
  assert.deepEqual(stopped, ["starting"])
  assert.deepEqual(played, ["starting", "failed"])
})

test("leaving the session stops it and drops the rest", async () => {
  const { speaker, played, stopped, discarded, tick } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  speaker.view("t", undefined)
  assert.deepEqual(stopped, ["one"])
  assert.deepEqual(discarded, ["two"])
  await tick()
  speaker.view("t", "a")
  assert.deepEqual(played, ["one"])
})

test("stop drops the rest but later messages still play", async () => {
  const { speaker, played, discarded, tick } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  speaker.stop()
  await tick()
  assert.deepEqual(discarded, ["two"])
  speaker.add("a", "three", "queue")
  assert.deepEqual(played, ["one", "three"])
})

test("replays the last message heard, as often as asked", async () => {
  const { speaker, played, discarded, finish } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "done", "replace")
  await finish()
  assert.equal(speaker.replay("a"), true)
  await finish()
  assert.equal(speaker.replay("a"), true)
  assert.deepEqual(played, ["done", "done", "done"])
  assert.deepEqual(discarded, [])
})

test("replays a message cut off by stop, but not the dropped rest", async () => {
  const { speaker, played, discarded, tick, finish } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  speaker.stop()
  await tick()
  assert.equal(speaker.replay("a"), true)
  await finish()
  assert.deepEqual(played, ["one", "one"])
  assert.deepEqual(discarded, ["two"])
})

test("replays a session's message only while it is viewed", async () => {
  const { speaker, played, tick } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "for a", "replace")
  speaker.view("t", "b")
  await tick()
  assert.equal(speaker.replay("a"), false)
  speaker.view("t", "a")
  assert.deepEqual(played, ["for a"])
  assert.equal(speaker.replay("a"), true)
  assert.deepEqual(played, ["for a", "for a"])
})

test("replay restarts the message playing, then the rest follow", async () => {
  const { speaker, played, stopped, finish } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  assert.equal(speaker.replay("a"), true)
  assert.deepEqual(stopped, ["one"])
  await finish()
  assert.deepEqual(played, ["one", "one", "two"])
})

test("nothing to replay in a session that has not spoken", () => {
  const { speaker, played } = fixture()
  speaker.view("t", "a")
  speaker.add("b", "for b", "replace")
  assert.equal(speaker.replay("a"), false)
  assert.deepEqual(played, [])
})

test("keeps the last message of only the 20 most recently heard sessions", async () => {
  const { speaker, discarded, finish } = fixture()
  for (let i = 0; i <= 20; i++) {
    speaker.view("t", `s${i}`)
    speaker.add(`s${i}`, `for s${i}`, "replace")
    await finish()
  }
  assert.deepEqual(discarded, ["for s0"])
  speaker.view("t", "s0")
  assert.equal(speaker.replay("s0"), false)
  speaker.view("t", "s1")
  assert.equal(speaker.replay("s1"), true)
})

test("switching sessions plays the newly viewed one", () => {
  const { speaker, played, stopped } = fixture()
  speaker.add("b", "for b", "replace")
  speaker.view("t", "a")
  speaker.add("a", "for a", "replace")
  speaker.view("t", "b")
  assert.deepEqual(stopped, ["for a"])
  assert.deepEqual(played, ["for a", "for b"])
})

test("reports which session is speaking", async () => {
  const { speaker, speaking, finish } = fixture()
  speaker.view("t", "a")
  speaker.add("a", "one", "queue")
  speaker.add("a", "two", "queue")
  await finish()
  speaker.stop()
  assert.deepEqual(speaking, ["a", undefined, "a", undefined])
})

test("close stops and frees every session's messages", async () => {
  const { speaker, played, stopped, discarded, tick } = fixture()
  speaker.add("b", "for b", "replace")
  speaker.view("t", "a")
  speaker.add("a", "for a", "replace")
  speaker.close()
  assert.deepEqual(stopped, ["for a"])
  assert.deepEqual(discarded.sort(), ["for a", "for b"])
  await tick()
  speaker.view("t", "b")
  assert.deepEqual(played, ["for a"])
})
