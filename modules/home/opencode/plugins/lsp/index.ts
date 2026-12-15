// HACK: OpenCode V2 accepts the `lsp` config but runs no language servers, so
// this plugin runs the configured ones itself: the lsp tool, and diagnostics
// appended to read, edit, patch and write results.
// Upstream: anomalyco/opencode#38528
// Remove when: an OpenCode release fixes anomalyco/opencode#38528 (V2 runs the configured lsp servers and reports their diagnostics after edits).
//
// The shell hooks in setup (workdir resolution and the direnv environment) are
// not LSP: move them to another plugin before deleting this one.
import { spawn } from "node:child_process"
import type { ChildProcessWithoutNullStreams } from "node:child_process"
import { constants } from "node:fs"
import { access, readFile, readdir } from "node:fs/promises"
import path from "node:path"
import { pathToFileURL } from "node:url"
import { stripVTControlCharacters } from "node:util"

import { Plugin } from "@opencode/plugin"

interface ServerConfig {
  command: readonly [string, ...string[]]
  disabled?: boolean
  env?: NodeJS.ProcessEnv
  extensions: string[]
  initialization?: unknown
}

interface Server extends ServerConfig {
  id: string
  roots: string[]
}

interface Diagnostic {
  message?: unknown
  range?: { start?: { character?: number; line?: number } }
  severity?: number
}

interface RpcMessage {
  error?: { code?: number; message?: string }
  id?: number
  jsonrpc?: "2.0"
  method?: string
  params?: unknown
  result?: unknown
}

type DiagnosticWaiter = (items: Diagnostic[]) => void

// From experimental/serverStatus, which only rust-analyzer sends.
interface Readiness {
  quiescent?: boolean
  waiters: Array<() => void>
}

interface Client {
  diagnosticVersions: Map<string, number>
  diagnosticWaiters: Map<string, DiagnosticWaiter[]>
  diagnostics: Map<string, Diagnostic[]>
  documents?: Map<string, { text: string; version: number }>
  // Rejects once the server has exited, so a wait for something it will never send can end.
  exited: Promise<never>
  name?: string
  notify(method: string, params?: unknown): void
  process: ChildProcessWithoutNullStreams
  pullDiagnostics?: boolean
  readiness: Readiness
  request<Result = unknown>(method: string, params?: unknown, timeout?: number): Promise<Result>
  server?: Server
}

class TimeoutError extends Error {}

// Servers come from each project's dev shell, so a project without one has none; that is not a failure.
class NotInstalledError extends Error {}

class BlockedEnvrcError extends Error {}

interface ClientEntry {
  idleTimer?: NodeJS.Timeout
  promise: Promise<Client>
  uses: number
}

interface LspInput {
  character?: number
  file: string
  line?: number
  operation: "definition" | "diagnostics" | "document_symbols" | "hover" | "workspace_symbols"
  query?: string
}

const clients = new Map<string, ClientEntry>()
const cargoWorkspaces = new Map<string, Promise<string>>()
const defaultIdleTimeoutMs = 30 * 60 * 1000
// rust-analyzer takes about 8s to re-pull an 8,000-line file after an item-level edit, on an idle machine.
const defaultDiagnosticTimeoutMs = 30_000

const languageIDs: Record<string, string> = {
  ".bash": "shellscript",
  ".hs": "haskell",
  ".ksh": "shellscript",
  ".lhs": "haskell",
  ".lua": "lua",
  ".nix": "nix",
  ".rs": "rust",
  ".sh": "shellscript",
  ".ts": "typescript",
  ".tsx": "typescriptreact",
  ".yaml": "yaml",
  ".yml": "yaml",
  ".zsh": "shellscript",
}

function rootsFor(extensions: string[]): string[] {
  if (extensions.some((extension) => extension === ".hs" || extension === ".lhs")) {
    return ["hie.yaml", "cabal.project", "stack.yaml", "*.cabal"]
  }
  if (extensions.includes(".rs")) return ["Cargo.toml", ".git"]
  // typescript-language-server type-checks with the typescript under its root, so a monorepo whose packages pin
  // different versions needs one server per package.
  if (extensions.some((extension) => extension === ".ts" || extension === ".tsx")) return ["package.json", ".git"]
  if (extensions.includes(".nix")) return ["flake.nix", "default.nix", ".git"]
  if (extensions.includes(".lua")) return [".luarc.json", ".luarc.jsonc", ".git"]
  return [".git"]
}

function capture(
  command: string,
  args: string[],
  cwd: string,
  env: NodeJS.ProcessEnv,
): Promise<{ error?: string; stdout: string }> {
  return new Promise((resolve) => {
    const child = spawn(command, args, { cwd, env, stdio: ["ignore", "pipe", "pipe"] })
    const chunks: Buffer[] = []
    const errors: Buffer[] = []
    child.stdout.on("data", (chunk) => chunks.push(chunk))
    child.stderr.on("data", (chunk) => errors.push(chunk))
    child.on("error", (error) => resolve({ stdout: "", error: error.message }))
    child.on("close", (code) => {
      const stdout = Buffer.concat(chunks).toString().trim()
      if (code === 0) resolve({ stdout })
      else resolve({ stdout, error: Buffer.concat(errors).toString().trim() || `${command} exited with ${code}` })
    })
  })
}

async function direnvChanges(
  cwd: string,
  env: NodeJS.ProcessEnv,
): Promise<{ changes: Record<string, unknown>; error?: string; blocked?: string }> {
  const result = await capture("direnv", ["export", "json"], cwd, { ...env, DIRENV_NO_TMUX_RENAME: "1" })
  const blocked = /^direnv: error (\/.*) is blocked\. Run `direnv allow` to approve its content$/m.exec(
    stripVTControlCharacters(result.error ?? ""),
  )?.[1]
  if (result.error !== undefined && !blocked) return { changes: {}, error: result.error }
  try {
    // Even a blocked export emits the changes that unload the previous project's environment.
    const changes = result.stdout ? (JSON.parse(result.stdout) as Record<string, unknown>) : {}
    return blocked ? { changes, blocked } : { changes }
  } catch {
    return { changes: {}, error: "direnv returned invalid JSON" }
  }
}

// Every rust-analyzer loads its crate's whole workspace, so the workspace's crates share one.
function cargoWorkspace(crate: string): Promise<string> {
  const cached = cargoWorkspaces.get(crate)
  if (cached) return cached
  const located = (async () => {
    const loaded = await direnvChanges(crate, globalThis.process.env)
    // Retry next time: `direnv allow` doesn't restart OpenCode, and the server can't start until then anyway.
    if (loaded.blocked) {
      cargoWorkspaces.delete(crate)
      return crate
    }
    if (loaded.error !== undefined) cargoWorkspaces.delete(crate)
    const env = applyEnvironment(globalThis.process.env, loaded.changes)
    const args = ["locate-project", "--workspace", "--message-format", "plain"]
    const result = await capture("cargo", args, crate, env)
    // Cargo refuses a crate inside a workspace's directory that isn't a member; it is its own root.
    return result.error === undefined && result.stdout ? path.dirname(result.stdout) : crate
  })()
  cargoWorkspaces.set(crate, located)
  return located
}

function applyEnvironment(env: NodeJS.ProcessEnv, changes: Record<string, unknown>): NodeJS.ProcessEnv {
  const result = { ...env }
  for (const [key, value] of Object.entries(changes)) {
    if (value === null) delete result[key]
    else result[key] = String(value)
  }
  return result
}

async function installed(command: string, env: NodeJS.ProcessEnv): Promise<boolean> {
  const executable = (candidate: string): Promise<boolean> =>
    access(candidate, constants.X_OK).then(
      () => true,
      () => false,
    )
  if (command.includes("/")) return executable(command)
  for (const directory of (env.PATH ?? "").split(path.delimiter)) {
    if (directory && (await executable(path.join(directory, command)))) return true
  }
  return false
}

function rpc(server: Server, root: string, env: NodeJS.ProcessEnv, onStop: () => void): Client {
  const process = spawn(server.command[0], server.command.slice(1), {
    cwd: root,
    env,
    stdio: ["pipe", "pipe", "pipe"],
  })
  let buffer = Buffer.alloc(0)
  let nextID = 1
  let stopped = false
  const pending = new Map<number, { reject: (error: Error) => void; resolve: (value: unknown) => void }>()
  const diagnostics = new Map<string, Diagnostic[]>()
  const diagnosticVersions = new Map<string, number>()
  const diagnosticWaiters = new Map<string, DiagnosticWaiter[]>()
  const readiness: Readiness = { waiters: [] }
  const exited = Promise.withResolvers<never>()
  // A server can exit while nothing waits on it, which must not be an unhandled rejection.
  exited.promise.catch(() => undefined)
  process.stderr.resume()
  // A write that races the server's exit fails with EPIPE; the exit handler reports the exit itself.
  process.stdin.on("error", () => undefined)

  const send = (message: RpcMessage): void => {
    if (stopped || !process.stdin.writable) throw new Error(`${server.command[0]} has exited`)
    const body = JSON.stringify(message)
    process.stdin.write(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`)
  }

  const notify = (method: string, params?: unknown): void =>
    send(params === undefined ? { jsonrpc: "2.0", method } : { jsonrpc: "2.0", method, params })

  const request = <Result = unknown>(method: string, params?: unknown, timeout = 30_000): Promise<Result> =>
    new Promise<Result>((resolve, reject) => {
      const id = nextID++
      // Answers arrive on a later tick, and a send that throws leaves no timer or pending entry behind.
      send(params === undefined ? { jsonrpc: "2.0", id, method } : { jsonrpc: "2.0", id, method, params })
      const timer = setTimeout(() => {
        pending.delete(id)
        reject(new TimeoutError(`${method} timed out`))
      }, timeout)
      pending.set(id, {
        resolve: (value: unknown) => {
          clearTimeout(timer)
          resolve(value as Result)
        },
        reject: (error) => {
          clearTimeout(timer)
          reject(error)
        },
      })
    })

  const publishDiagnostics = (params: { diagnostics?: Diagnostic[]; uri?: string }): void => {
    if (!params.uri) return
    diagnostics.set(params.uri, params.diagnostics ?? [])
    diagnosticVersions.set(params.uri, (diagnosticVersions.get(params.uri) ?? 0) + 1)
    const waiters = diagnosticWaiters.get(params.uri)
    if (!waiters) return
    diagnosticWaiters.delete(params.uri)
    for (const resolve of waiters) resolve(params.diagnostics ?? [])
  }

  const handle = (message: RpcMessage): void => {
    if (message.id !== undefined && (message.result !== undefined || message.error !== undefined)) {
      const waiter = pending.get(message.id)
      if (!waiter) return
      pending.delete(message.id)
      if (message.error) {
        const error = new Error(message.error.message ?? JSON.stringify(message.error))
        waiter.reject(Object.assign(error, { code: message.error.code }))
      } else waiter.resolve(message.result)
      return
    }

    if (message.method === "textDocument/publishDiagnostics") {
      publishDiagnostics((message.params ?? {}) as { diagnostics?: Diagnostic[]; uri?: string })
      return
    }

    if (message.method === "experimental/serverStatus") {
      const quiescent = (message.params as { quiescent?: unknown } | undefined)?.quiescent
      if (typeof quiescent !== "boolean") return
      readiness.quiescent = quiescent
      if (!quiescent) return
      const waiters = readiness.waiters
      readiness.waiters = []
      for (const resolve of waiters) resolve()
      return
    }

    if (message.id === undefined) return
    let result = null
    if (message.method === "workspace/configuration") {
      const params = (message.params ?? {}) as { items?: unknown[] }
      result = (params.items ?? []).map(() => server.initialization ?? null)
    }
    if (message.method === "workspace/workspaceFolders") {
      result = [{ name: path.basename(root), uri: pathToFileURL(root).href }]
    }
    send({ jsonrpc: "2.0", id: message.id, result })
  }

  process.stdout.on("data", (chunk) => {
    buffer = Buffer.concat([buffer, chunk])
    while (true) {
      const headerEnd = buffer.indexOf("\r\n\r\n")
      if (headerEnd < 0) return
      const header = buffer.subarray(0, headerEnd).toString()
      const length = Number(/content-length:\s*(\d+)/i.exec(header)?.[1])
      if (!Number.isFinite(length)) {
        buffer = buffer.subarray(headerEnd + 4)
        continue
      }
      const bodyStart = headerEnd + 4
      if (buffer.length < bodyStart + length) return
      const body = buffer.subarray(bodyStart, bodyStart + length).toString()
      buffer = buffer.subarray(bodyStart + length)
      try {
        handle(JSON.parse(body) as RpcMessage)
      } catch {
        // Ignore malformed server output and continue processing later messages.
      }
    }
  })

  const fail = (error: Error): void => {
    if (stopped) return
    stopped = true
    for (const waiter of pending.values()) waiter.reject(error)
    pending.clear()
    exited.reject(error)
    onStop()
  }
  process.on("error", fail)
  process.on("exit", (code, signal) => fail(new Error(`${server.command[0]} exited with status ${code ?? signal}`)))

  return {
    request,
    notify,
    exited: exited.promise,
    diagnostics,
    diagnosticVersions,
    diagnosticWaiters,
    process,
    readiness,
  }
}

async function start(server: Server, root: string, onStop: () => void): Promise<Client> {
  const loaded = await direnvChanges(root, globalThis.process.env)
  if (loaded.blocked) throw new BlockedEnvrcError(`${loaded.blocked} is blocked; run direnv allow there if trusted`)
  if (loaded.error) throw new Error(`Failed to load the project direnv environment: ${loaded.error}`)
  const changes = loaded.changes
  const env = {
    ...applyEnvironment(globalThis.process.env, changes),
    ...(server.env ?? {}),
    // Direnv rollback can remove the opt-out set by the OpenCode wrapper.
    DIRENV_NO_TMUX_RENAME: "1",
  }
  // Bun fails a missing command's spawn by closing its stdin first, which would read as the server exiting.
  if (!(await installed(server.command[0], env))) {
    throw new NotInstalledError(`${server.command[0]} is not installed for ${root}: no dev shell there provides it`)
  }
  const client = rpc(server, root, env, onStop)
  const initialized = await client.request<{
    capabilities?: { diagnosticProvider?: unknown }
    serverInfo?: { name?: unknown }
  } | null>(
    "initialize",
    {
      processId: globalThis.process.pid,
      rootUri: pathToFileURL(root).href,
      workspaceFolders: [{ name: path.basename(root), uri: pathToFileURL(root).href }],
      capabilities: {
        experimental: { serverStatusNotification: true },
        window: { workDoneProgress: true },
        workspace: { configuration: true, workspaceFolders: true },
        textDocument: {
          synchronization: { didOpen: true, didChange: true },
          publishDiagnostics: { relatedInformation: true },
          diagnostic: { dynamicRegistration: false },
        },
      },
      initializationOptions: server.initialization ?? {},
    },
    120_000,
  )
  const name = initialized?.serverInfo?.name
  // Its first status can arrive after the answer to the first pull, which is empty.
  if (name === "rust-analyzer") client.readiness.quiescent ??= false
  client.notify("initialized", {})
  return {
    ...client,
    name: typeof name === "string" ? name : path.basename(server.command[0]),
    server,
    pullDiagnostics: Boolean(initialized?.capabilities?.diagnosticProvider),
  }
}

function waitForExit(process: ChildProcessWithoutNullStreams, timeout: number): Promise<boolean> {
  if (process.exitCode !== null) return Promise.resolve(true)
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      process.off("exit", exited)
      resolve(false)
    }, timeout)
    const exited = () => {
      clearTimeout(timer)
      resolve(true)
    }
    process.once("exit", exited)
  })
}

async function stop(client: Client): Promise<void> {
  if (client.process.exitCode !== null) return
  await client.request("shutdown", null, 5_000).catch(() => undefined)
  if (client.process.exitCode !== null) return
  try {
    client.notify("exit")
  } catch {
    // Continue to signals if the server closed its input without exiting.
  }
  if (await waitForExit(client.process, 2_000)) return
  client.process.kill("SIGTERM")
  if (await waitForExit(client.process, 2_000)) return
  client.process.kill("SIGKILL")
}

async function findRoot(server: Server, file: string, boundary: string): Promise<string> {
  let directory = path.dirname(file)
  // Outside the session directory, the session's project is no root for a file without markers.
  const relative = path.relative(boundary, file)
  const outside = relative === ".." || relative.startsWith(`..${path.sep}`) || path.isAbsolute(relative)
  const fallback = outside ? directory : boundary
  while (true) {
    const entries: string[] = await readdir(directory).catch(() => [])
    if (
      server.roots.some((marker) =>
        marker.startsWith("*.") ? entries.some((entry) => entry.endsWith(marker.slice(1))) : entries.includes(marker),
      )
    ) {
      return directory
    }
    if (directory === boundary || directory === path.dirname(directory)) return fallback
    directory = path.dirname(directory)
  }
}

async function rootFor(server: Server, file: string, boundary: string): Promise<string> {
  const root = await findRoot(server, file, boundary)
  if (!server.extensions.includes(".rs")) return root
  const entries: string[] = await readdir(root).catch(() => [])
  return entries.includes("Cargo.toml") ? cargoWorkspace(root) : root
}

// Until the workspace has loaded, rust-analyzer answers as if it were empty.
async function ready(client: Client, deadline: number): Promise<void> {
  const readiness = client.readiness
  if (readiness.quiescent !== false) return
  const loading = new Promise<boolean>((resolve) => {
    const done = (): void => {
      clearTimeout(timer)
      resolve(true)
    }
    const timer = setTimeout(
      () => {
        readiness.waiters = readiness.waiters.filter((waiter) => waiter !== done)
        resolve(false)
      },
      Math.max(deadline - Date.now(), 0),
    )
    readiness.waiters.push(done)
  })
  const loaded = await Promise.race([loading, client.exited])
  if (!loaded) throw new Error(`${client.name} was still loading the workspace, so there is no result yet`)
}

function waitForDiagnostics(client: Client, uri: string, since: number, timeout = 30_000): Promise<Diagnostic[]> {
  return new Promise<Diagnostic[]>((resolve) => {
    if ((client.diagnosticVersions.get(uri) ?? 0) > since) {
      return setTimeout(() => resolve(client.diagnostics.get(uri) ?? []), 300)
    }
    const timer = setTimeout(() => {
      const waiters = client.diagnosticWaiters.get(uri) ?? []
      client.diagnosticWaiters.set(
        uri,
        waiters.filter((waiter) => waiter !== done),
      )
      resolve(client.diagnostics.get(uri) ?? [])
    }, timeout)
    const done = (items: Diagnostic[]): void => {
      clearTimeout(timer)
      setTimeout(() => resolve(client.diagnostics.get(uri) ?? items), 300)
    }
    client.diagnosticWaiters.set(uri, [...(client.diagnosticWaiters.get(uri) ?? []), done])
  })
}

// ContentModified and ServerCancelled: rust-analyzer cancels pulls when any document changes.
const retriedPullErrors = new Set([-32801, -32802])

// Pulls answer for the current text, and do not wait for a push that is skipped when nothing changed.
async function pullDiagnostics(client: Client, uri: string, timeout: number): Promise<Diagnostic[]> {
  const deadline = Date.now() + timeout
  while (true) {
    await ready(client, deadline)
    try {
      const report = await client.request<{ items?: Diagnostic[] } | null>(
        "textDocument/diagnostic",
        { textDocument: { uri } },
        Math.max(deadline - Date.now(), 1),
      )
      // A workspace reload that began during the pull leaves its answer as empty as one before the first load.
      if (client.readiness.quiescent === false) continue
      return report?.items ?? []
    } catch (error: unknown) {
      if (error instanceof TimeoutError) {
        throw new Error(`${client.name} was still analysing after ${timeout / 1000}s, so this is not a clean result`)
      }
      const code = (error as { code?: unknown }).code
      if (typeof code !== "number" || !retriedPullErrors.has(code) || Date.now() >= deadline) throw error
    }
  }
}

async function open(
  client: Client,
  file: string,
): Promise<{ changed: boolean; diagnosticVersion: number; uri: string }> {
  const text = await readFile(file, "utf8")
  const uri = pathToFileURL(file).href
  const diagnosticVersion = client.diagnosticVersions.get(uri) ?? 0
  const previous = client.documents?.get(uri)
  if (!client.documents) client.documents = new Map()
  if (previous === undefined) {
    client.documents.set(uri, { version: 0, text })
    client.notify("textDocument/didOpen", {
      textDocument: { uri, languageId: languageIDs[path.extname(file)] ?? "plaintext", version: 0, text },
    })
    return { uri, changed: true, diagnosticVersion }
  } else if (previous.text !== text) {
    const version = previous.version + 1
    client.documents.set(uri, { version, text })
    client.notify("textDocument/didChange", {
      textDocument: { uri, version },
      contentChanges: [{ text }],
    })
    return { uri, changed: true, diagnosticVersion }
  }
  return { uri, changed: false, diagnosticVersion }
}

function formatDiagnostics(file: string, diagnostics: Diagnostic[]): string {
  const labels = ["", "error", "warning", "information", "hint"]
  return diagnostics
    .map((diagnostic) => {
      const start = diagnostic.range?.start ?? {}
      const location = `${(start.line ?? 0) + 1}:${(start.character ?? 0) + 1}`
      const severity = labels[diagnostic.severity ?? 0] ?? "diagnostic"
      const message = String(diagnostic.message ?? "")
        .replace(/\s+/g, " ")
        .trim()
      return `${file}:${location}: ${severity}: ${message}`
    })
    .join("\n")
}

function position(input: Pick<LspInput, "character" | "line">): { character: number; line: number } {
  return {
    line: Math.max(0, (input.line ?? 1) - 1),
    character: Math.max(0, (input.character ?? 1) - 1),
  }
}

export default Plugin.define({
  id: "bbrian.lsp",
  setup: async (ctx) => {
    const options = ctx.options as {
      diagnosticTimeoutMs?: unknown
      idleTimeoutMs?: unknown
      servers?: Record<string, unknown>
    }
    const duration = (value: unknown, fallback: number): number =>
      typeof value === "number" && Number.isFinite(value) && value > 0 ? value : fallback
    const idleTimeoutMs = duration(options.idleTimeoutMs, defaultIdleTimeoutMs)
    const diagnosticTimeoutMs = duration(options.diagnosticTimeoutMs, defaultDiagnosticTimeoutMs)
    const servers = Object.entries(options.servers ?? {}).flatMap(([id, value]): Server[] => {
      if (!value || typeof value !== "object") return []
      const configured = value as Partial<ServerConfig>
      const command = Array.isArray(configured.command)
        ? configured.command.filter((item): item is string => typeof item === "string")
        : []
      if (configured.disabled || command.length === 0) return []
      const extensions = Array.isArray(configured.extensions)
        ? configured.extensions.filter((item): item is string => typeof item === "string")
        : []
      return [{ ...configured, command: command as [string, ...string[]], id, extensions, roots: rootsFor(extensions) }]
    })

    const stopWhenIdle = (key: string, entry: ClientEntry): void => {
      entry.idleTimer = setTimeout(() => {
        if (clients.get(key) !== entry) return
        clients.delete(key)
        void entry.promise.then(stop).catch(() => undefined)
      }, idleTimeoutMs)
      entry.idleTimer.unref()
    }

    // The idle timer runs only while nothing uses the server, so it cannot stop one mid-request.
    const withClient = async <T>(server: Server, root: string, use: (client: Client) => Promise<T>): Promise<T> => {
      const key = `${server.id}\0${root}`
      let entry = clients.get(key)
      if (!entry) {
        const created = { uses: 0 } as ClientEntry
        entry = created
        const remove = () => {
          if (clients.get(key) !== created) return
          clearTimeout(created.idleTimer)
          clients.delete(key)
        }
        created.promise = start(server, root, remove).catch((error: unknown) => {
          remove()
          throw error
        })
        clients.set(key, created)
      }
      entry.uses++
      clearTimeout(entry.idleTimer)
      try {
        return await use(await entry.promise)
      } finally {
        // A server that exited or failed to start has already left the map.
        if (--entry.uses === 0 && clients.get(key) === entry) stopWhenIdle(key, entry)
      }
    }

    const diagnosticsFor = async (directory: string, value: string): Promise<string> => {
      const file = path.resolve(directory, value)
      const server = servers.find((candidate) => candidate.extensions.includes(path.extname(file)))
      if (!server) return ""
      const root = await rootFor(server, file, directory)
      const diagnostics = await withClient(server, root, async (client) => {
        const { uri, changed, diagnosticVersion } = await open(client, file)
        // Pull servers may still push results that lag the text, such as rust-analyzer's cargo check.
        if (client.pullDiagnostics) return pullDiagnostics(client, uri, diagnosticTimeoutMs)
        if (!changed && client.diagnostics.has(uri)) return client.diagnostics.get(uri) ?? []
        // Without the race, a server that exits before publishing would look clean once the wait times out.
        return Promise.race([waitForDiagnostics(client, uri, diagnosticVersion, diagnosticTimeoutMs), client.exited])
      })
      return diagnostics.length > 0 ? formatDiagnostics(value, diagnostics) : ""
    }

    await ctx.tool.hook("execute.before", async (invocation) => {
      if (invocation.tool !== "shell" || !invocation.input || typeof invocation.input !== "object") return
      const input = invocation.input as { workdir?: unknown }
      const session = await ctx.session.get({ sessionID: invocation.sessionID })
      input.workdir = path.resolve(
        session.location.directory,
        typeof input.workdir === "string" ? input.workdir : session.location.directory,
      )
    })

    await ctx.shell.hook("create.before", async (invocation) => {
      const loaded = await direnvChanges(invocation.cwd, invocation.env)
      if (loaded.error) throw new Error(`Failed to load the shell direnv environment: ${loaded.error}`)
      if (loaded.blocked) {
        // The shell hook has no tool-call ID. Write to this command's stderr so concurrent shells get their own notice.
        invocation.command = `printf '%s\\n' 'The .envrc is blocked; running without it. Run direnv allow here if trusted.' >&2\n${invocation.command}`
      }
      for (const [key, value] of Object.entries(loaded.changes)) {
        if (value === null) delete invocation.env[key]
        else invocation.env[key] = String(value)
      }
      // Preserve the opt-out in commands launched after direnv has rolled back.
      invocation.env.DIRENV_NO_TMUX_RENAME = "1"
    })

    await ctx.tool.transform((tools) => {
      tools.add({
        name: "lsp",
        description:
          "Query the configured Bash, Haskell, Lua, Nix, Rust, TypeScript, or YAML language server. Diagnostics are added automatically to supported file reads and changes; use diagnostics only for an explicit recheck.",
        input: {
          type: "object",
          properties: {
            operation: {
              type: "string",
              enum: ["diagnostics", "hover", "definition", "document_symbols", "workspace_symbols"],
            },
            file: {
              type: "string",
              description: "Supported source file, absolute or relative to the session directory",
            },
            line: { type: "integer", minimum: 1, description: "1-based line for hover or definition" },
            character: { type: "integer", minimum: 1, description: "1-based character for hover or definition" },
            query: { type: "string", description: "Query for workspace_symbols" },
          },
          required: ["operation", "file"],
          additionalProperties: false,
        },
        options: { codemode: false, permission: "lsp" },
        execute: async (rawInput, toolContext) => {
          const input = rawInput as LspInput
          const session = await ctx.session.get({ sessionID: toolContext.sessionID })
          const directory = session.location.directory
          if (input.operation === "diagnostics") {
            return { content: await diagnosticsFor(directory, input.file) }
          }
          const file = path.resolve(directory, input.file)
          const server = servers.find((candidate) => candidate.extensions.includes(path.extname(file)))
          if (!server) throw new Error(`No configured language server for: ${file}`)
          const root = await rootFor(server, file, directory)
          const result = await withClient(server, root, async (client) => {
            const { uri } = await open(client, file)
            await ready(client, Date.now() + diagnosticTimeoutMs)
            if (input.operation === "hover") {
              return client.request("textDocument/hover", { textDocument: { uri }, position: position(input) })
            }
            if (input.operation === "definition") {
              return client.request("textDocument/definition", { textDocument: { uri }, position: position(input) })
            }
            if (input.operation === "document_symbols") {
              return client.request("textDocument/documentSymbol", { textDocument: { uri } })
            }
            return client.request("workspace/symbol", { query: input.query ?? "" })
          })

          return { content: JSON.stringify(result ?? null, null, 2) }
        },
      })
    })

    await ctx.tool.hook("execute.after", async (event) => {
      if (event.status !== "completed" || !["edit", "patch", "read", "write"].includes(event.tool)) return

      const output = event.result.output as
        | { applied?: Array<{ target?: unknown; type?: unknown }>; target?: unknown }
        | undefined
      const input = event.input as { path?: unknown } | undefined
      const paths: unknown[] =
        event.tool === "patch"
          ? (output?.applied ?? []).filter((item) => item.type !== "delete").map((item) => item.target)
          : event.tool === "write"
            ? [output?.target]
            : [input?.path]
      const session = await ctx.session.get({ sessionID: event.sessionID })
      const messages: string[] = []

      for (const value of new Set(paths.filter((item): item is string => typeof item === "string"))) {
        try {
          const message = await diagnosticsFor(session.location.directory, value)
          if (message) messages.push(message)
        } catch (error: unknown) {
          // Reading a project's source needs none of its diagnostics; a change to it does.
          if (event.tool === "read" && (error instanceof NotInstalledError || error instanceof BlockedEnvrcError)) continue
          messages.push(
            `LSP diagnostics unavailable for ${value}: ${error instanceof Error ? error.message : String(error)}`,
          )
        }
      }

      if (messages.length > 0) {
        const text = messages.join("\n\n")
        const result = event.result as { content: unknown }
        result.content = Array.isArray(result.content)
          ? [...result.content, { type: "text", text }]
          : `${result.content ?? ""}${result.content ? "\n\n" : ""}${text}`
      }
    })

    return async () => {
      const running = [...clients.values()]
      clients.clear()
      await Promise.all(
        running.map(async (entry) => {
          clearTimeout(entry.idleTimer)
          const client = await entry.promise.catch(() => undefined)
          if (!client) return
          await stop(client)
        }),
      )
    }
  },
})
