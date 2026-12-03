import assert from "node:assert/strict"
import { once } from "node:events"
import { mkdtemp, rm } from "node:fs/promises"
import { createConnection } from "node:net"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { spawn } from "node:child_process"
import { setTimeout as sleep } from "node:timers/promises"
import test from "node:test"

import { presenceClient, presenceServer, remotePresence, remoteReporter } from "./presence.ts"

async function until(predicate: () => boolean) {
  for (let i = 0; i < 200; i++) {
    if (predicate()) return
    await sleep(10)
  }
  assert.fail("Presence did not converge")
}

test("full tab snapshots merge across clients; closing the last owner removes attachment", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const server = await presenceServer(path, () => undefined)
  const first = presenceClient(async () => path)
  const second = presenceClient(async () => path)
  try {
    first.update(["ses_a", "ses_background"], "%1")
    second.update(["ses_a"], "%2")
    await until(() => server.sessions().size === 2)
    assert.equal(server.sessions().get("ses_a"), "%1")
    first.update(["ses_background"])
    await until(() => server.sessions().get("ses_a") === "%2")
    await second.close()
    await until(() => !server.sessions().has("ses_a"))
    assert.deepEqual([...server.sessions().keys()], ["ses_background"])
    first.update([])
    await until(() => server.sessions().size === 0)
  } finally {
    await first.close()
    await second.close()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("a killed client leaves no stale attached session", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const server = await presenceServer(path, () => undefined)
  const child = spawn(process.execPath, ["--input-type=module", "-e", `
    import {createConnection} from 'node:net'
    const socket = createConnection(${JSON.stringify(path)})
    socket.on('connect', () => socket.write('{"sessions":["ses_crash"],"pane":"%1"}\\n'))
  `], { stdio: "ignore" })
  try {
    await until(() => server.sessions().has("ses_crash"))
    const exited = once(child, "exit")
    child.kill("SIGKILL")
    await exited
    await until(() => server.sessions().size === 0)
  } finally {
    child.kill()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("clicks focus only an attached owner and its pane, and stop routing after its tab closes", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const raised: string[] = []
  const server = await presenceServer(path, () => undefined, (pane) => raised.push(pane))
  const focused: string[] = []
  const first = presenceClient(async () => path, () => assert.fail("Wrong TUI received focus"))
  const second = presenceClient(async () => path, (id) => focused.push(id))
  const click = async () => {
    const socket = createConnection(path)
    socket.end('"ses_target"\n')
    socket.resume() // Drain the delivery reply, or the socket never closes.
    await once(socket, "close")
  }
  try {
    first.update(["ses_other"], "%1")
    second.update(["ses_target"], "%2")
    await until(() => server.sessions().size === 2)
    await click()
    await until(() => focused.length === 1)
    assert.deepEqual(focused, ["ses_target"])
    assert.deepEqual(raised, ["%2"])
    second.update([], "%2")
    await until(() => !server.sessions().has("ses_target"))
    await click()
    assert.deepEqual(focused, ["ses_target"])
    assert.deepEqual(raised, ["%2"])
  } finally {
    await first.close()
    await second.close()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("a session no TUI has open goes to the TUI in its directory, and the requester learns who took it", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const server = await presenceServer(path, () => undefined)
  const focused: string[] = []
  const conf = presenceClient(async () => path, (id) => focused.push(id))
  const other = presenceClient(async () => path, () => assert.fail("Wrong TUI received focus"))
  const request = async (message: unknown) => {
    const socket = createConnection(path)
    let reply = ""
    socket.setEncoding("utf8")
    socket.on("data", (chunk) => { reply += chunk })
    socket.end(JSON.stringify(message) + "\n")
    await once(socket, "close")
    return JSON.parse(reply)
  }
  try {
    conf.update(["ses_open"], "%1", { directory: "/home/me/conf" })
    other.update([], "%2", { directory: "/home/me/wt" })
    await until(() => server.sessions().size === 1)
    assert.equal(await request({ session: "ses_new", directory: "/home/me/conf" }), true)
    await until(() => focused.length === 1)
    assert.deepEqual(focused, ["ses_new"])
    assert.equal(await request({ session: "ses_lost", directory: "/elsewhere" }), false)
    assert.equal(await request("ses_unknown"), false)
    assert.equal(await request("ses_open"), true)
    await until(() => focused.length === 2)
    assert.deepEqual(focused, ["ses_new", "ses_open"])
  } finally {
    await conf.close()
    await other.close()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("a session no TUI has open prefers the TUI at its repository root, then any TUI of its project", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const server = await presenceServer(path, () => undefined)
  const toWorktree: string[] = []
  const toRoot: string[] = []
  const worktree = presenceClient(async () => path, (id) => toWorktree.push(id))
  let root: ReturnType<typeof presenceClient> | undefined
  const request = async (message: unknown) => {
    const socket = createConnection(path)
    let reply = ""
    socket.setEncoding("utf8")
    socket.on("data", (chunk) => { reply += chunk })
    socket.end(JSON.stringify(message) + "\n")
    await once(socket, "close")
    return JSON.parse(reply)
  }
  try {
    // The worktree's TUI registers first, so only the directory makes the root win.
    worktree.update(["ses_wt"], "%1", { directory: "/repo-wt", project: "prj_repo" })
    await until(() => server.sessions().size === 1)
    root = presenceClient(async () => path, (id) => toRoot.push(id))
    root.update(["ses_root"], "%2", { directory: "/repo", project: "prj_repo" })
    await until(() => server.sessions().size === 2)
    assert.deepEqual([...server.directories()].sort(), ["/repo", "/repo-wt"])
    assert.equal(await request({ session: "ses_new", directory: "/repo", project: "prj_repo" }), true)
    await until(() => toRoot.length === 1)
    await root.close()
    await until(() => server.sessions().size === 1)
    assert.deepEqual([...server.directories()], ["/repo-wt"], "a closed TUI's launch directory goes with it")
    assert.equal(await request({ session: "ses_next", directory: "/repo", project: "prj_repo" }), true)
    await until(() => toWorktree.length === 1)
    assert.deepEqual([toRoot, toWorktree], [["ses_new"], ["ses_next"]])
    assert.equal(await request({ session: "ses_other", directory: "/other", project: "prj_other" }), false)
  } finally {
    await worktree.close()
    await root?.close()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("a connection that has not reported yet cannot stall close", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  const server = await presenceServer(path, () => undefined)
  const silent = createConnection(path)
  try {
    await once(silent, "connect")
    await Promise.race([
      server.close(),
      sleep(1000).then(() => assert.fail("close waited on a silent connection")),
    ])
  } finally {
    silent.destroy()
    await rm(directory, { recursive: true })
  }
})

test("reconnecting after a server restart reports the complete current tab list", async () => {
  const directory = await mkdtemp(join(tmpdir(), "oc-presence-"))
  const path = join(directory, "server.sock")
  let server = await presenceServer(path, () => undefined)
  const client = presenceClient(async () => path)
  try {
    client.update(["ses_before"])
    await until(() => server.sessions().has("ses_before"))
    await server.close()
    client.update(["ses_after"])
    server = await presenceServer(path, () => undefined)
    await until(() => server.sessions().has("ses_after"))
    assert.deepEqual([...server.sessions().keys()], ["ses_after"])
    const invalid = createConnection(path)
    await once(invalid, "connect")
    const closed = once(invalid, "close")
    invalid.write('{"invalid":"inventory"}\n')
    await closed
    assert.deepEqual([...server.sessions().keys()], ["ses_after"])
  } finally {
    await client.close()
    await server.close()
    await rm(directory, { recursive: true })
  }
})

test("remote reports merge across clients, refresh their expiry, and expire once they stop", async () => {
  let changes = 0
  const remote = remotePresence(() => { changes++ }, 100)
  try {
    remote.report("gimli", ["ses_b", "ses_a", "ses_a", "not-a-session"], "/repo-wt")
    remote.report("other", ["ses_c"])
    assert.deepEqual([...remote.sessions()].sort(), ["ses_a", "ses_b", "ses_c"])
    assert.deepEqual([...remote.directories()], ["/repo-wt"], "a report without a directory (an older TUI) adds none")
    assert.equal(changes, 2)
    // A repeat refreshes the expiry without a refresh of the notification.
    await sleep(60)
    remote.report("gimli", ["ses_a", "ses_b"])
    assert.equal(changes, 2)
    await sleep(60)
    assert.deepEqual([...remote.sessions()].sort(), ["ses_a", "ses_b"], "Only the client that stopped reporting expires")
    assert.equal(changes, 3)
    remote.report("gimli", [])
    assert.deepEqual([...remote.sessions()], [])
    assert.deepEqual([...remote.directories()], [])
    assert.equal(changes, 4)
  } finally {
    remote.close()
  }
})

test("the remote reporter sends changes in order, repeats them, and reports none on close", async () => {
  const sent: string[][] = []
  const reporter = remoteReporter(async (sessions) => { sent.push([...sessions]) }, 50)
  reporter.update(["ses_b", "ses_a"])
  reporter.update(["ses_a", "ses_b"])
  reporter.update(["ses_c"])
  await until(() => sent.length >= 3)
  assert.deepEqual(sent.slice(0, 3), [["ses_a", "ses_b"], ["ses_c"], ["ses_c"]], "An unchanged list is only sent again on the interval")
  await reporter.close()
  assert.deepEqual(sent.at(-1), [])
  const total = sent.length
  await sleep(120)
  assert.equal(sent.length, total, "Nothing is sent after close")
})
