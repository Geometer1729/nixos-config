// `git push` is judged without the model: pushing a branch other than the
// remote's default is routine (a PR's own branch), and so is pushing the
// checked-out branch. Force-with-lease is fine off the default branch; a plain
// force, deleting, tags, or updating the default branch from elsewhere asks.

/**
 * Splits a simple command into words, honouring quotes and dropping
 * redirections (`2>&1`, `>/dev/null`), which don't change what a command does
 * to a repository. Undefined when it isn't a simple command.
 */
export const words = (command: string): string[] | undefined => {
  const result: string[] = []
  let current = ""
  let started = false
  let quote: "'" | '"' | undefined
  // The redirection's target is the next word, which is dropped too.
  let target = false
  const finish = () => {
    if (started && !target) result.push(current)
    else if (started) target = false
    current = ""
    started = false
  }
  for (let index = 0; index < command.length; index++) {
    const character = command[index]!
    if (quote) {
      if (character === quote) quote = undefined
      else if (character === "\\" && quote === '"' && index + 1 < command.length) current += command[++index]
      else current += character
      continue
    }
    if (character === "'" || character === '"') {
      quote = character
      started = true
    } else if (character === "\\" && index + 1 < command.length) {
      current += command[++index]
      started = true
    } else if (/\s/.test(character)) {
      finish()
    } else if (character === ">" || character === "<" || (character === "&" && command[index + 1] === ">")) {
      // An unquoted fd number right before it belongs to the redirection.
      if (started && /^\d+$/.test(current)) {
        current = ""
        started = false
      } else finish()
      if (character === "&") index++
      // >>, <<
      if (command[index + 1] === command[index]) index++
      if (command[index + 1] === "&") {
        // >&2, 2>&1, >&-: the target is an fd.
        index++
        while (index + 1 < command.length && /[\d-]/.test(command[index + 1]!)) index++
      } else {
        target = true
      }
    } else if ("|&;()$`".includes(character)) {
      return undefined
    } else {
      current += character
      started = true
    }
  }
  if (quote || target && !started) return undefined
  finish()
  return result
}

export interface Push {
  /** The directory `-C` names, relative to the session's. */
  readonly directory?: string
  /** The remote it pushes to, when named. */
  readonly remote?: string
  /** Why it asks whatever the branches, when it does. */
  readonly risk?: string
  /** Forces with a lease: fine for any branch but the default. */
  readonly lease: boolean
  /** Branches it updates; empty for the current branch's upstream. */
  readonly branches: readonly string[]
  /** Names pushed without a colon or refs/heads/: a branch, or maybe a tag. */
  readonly bare: readonly string[]
  /** Pushes HEAD, which resolves to the current branch. */
  readonly head: boolean
}

const valued = new Set(["-o", "--push-option", "--repo", "--receive-pack", "--exec"])
const globalValued = new Set(["-C", "-c", "--git-dir", "--work-tree", "--namespace"])

/** A `git push` command, or undefined when the command is something else. */
export const parsePush = (command: string): Push | undefined => {
  const tokens = words(command)
  if (!tokens || tokens[0] !== "git") return undefined
  let index = 1
  let directory: string | undefined
  while (index < tokens.length && tokens[index]!.startsWith("-")) {
    const option = tokens[index]!
    if (option === "-C") directory = tokens[index + 1]
    index += globalValued.has(option) ? 2 : 1
  }
  if (tokens[index] !== "push") return undefined
  const positional: string[] = []
  const risks: string[] = []
  let lease = false
  for (index++; index < tokens.length; index++) {
    const token = tokens[index]!
    if (token === "--") {
      positional.push(...tokens.slice(index + 1))
      break
    }
    if (!token.startsWith("-") || token === "-") {
      positional.push(token)
      continue
    }
    if (valued.has(token)) {
      index++
      continue
    }
    if (token.startsWith("--force-with-lease") || token === "--force-if-includes") {
      lease = true
    } else if (token.startsWith("--force") || (!token.startsWith("--") && token.slice(1).includes("f"))) {
      risks.push("force-pushes without a lease, which can overwrite others' commits on the remote")
    } else if (token === "--delete" || (!token.startsWith("--") && token.slice(1).includes("d"))) {
      risks.push("deletes a branch or tag on the remote")
    } else if (token === "--mirror" || token === "--all" || token === "--branches" || token === "--tags" || token === "--prune") {
      risks.push(`pushes more than one branch (${token})`)
    }
  }
  const branches: string[] = []
  const bare: string[] = []
  let head = false
  for (const refspec of positional.slice(1)) {
    if (refspec.startsWith("+")) risks.push("force-pushes a refspec without a lease, which can overwrite others' commits")
    const spec = refspec.replace(/^\+/, "")
    const colon = spec.indexOf(":")
    const source = colon === -1 ? spec : spec.slice(0, colon)
    const target = colon === -1 ? spec : spec.slice(colon + 1)
    if (colon !== -1 && source === "") {
      risks.push(`deletes ${target} on the remote`)
      continue
    }
    if (target === "HEAD") {
      head = true
      continue
    }
    if (target.startsWith("refs/tags/") || (colon === -1 && source.startsWith("refs/tags/"))) {
      risks.push(`pushes the tag ${target}`)
      continue
    }
    if (target.startsWith("refs/") && !target.startsWith("refs/heads/")) {
      risks.push(`pushes to ${target}, which isn't a branch`)
      continue
    }
    const branch = target.replace(/^refs\/heads\//, "")
    branches.push(branch)
    if (colon === -1 && !target.startsWith("refs/heads/")) bare.push(branch)
  }
  return {
    ...(directory === undefined ? {} : { directory }),
    ...(positional[0] === undefined ? {} : { remote: positional[0] }),
    ...(risks.length > 0 ? { risk: [...new Set(risks)].join("; ") } : {}),
    lease,
    branches,
    bare,
    head,
  }
}

export interface Repository {
  /** The checked-out branch; undefined on a detached HEAD. */
  readonly current: string | undefined
  /** The remote's default branch (its HEAD), when known. */
  readonly defaultBranch: string | undefined
  /** Whether a name is a local branch (a bare name could be a tag). */
  readonly isBranch: (name: string) => boolean
}

const isDefault = (branch: string, repository: Repository) =>
  repository.defaultBranch === undefined ? branch === "main" || branch === "master" : branch === repository.defaultBranch

/** Why a push needs approval, or undefined when it's routine. */
export const pushRisk = (push: Push, repository: Repository): string | undefined => {
  if (push.risk) return `git push ${push.risk}`
  const { current } = repository
  const implicit = push.head || push.branches.length === 0
  if (!current && implicit) return "git push from a detached HEAD"
  const notBranch = push.bare.filter((name) => name !== current && !repository.isBranch(name))
  if (notBranch.length > 0) return `git push ${notBranch.join(", ")}, which isn't a local branch (a tag?)`
  const targets = [...new Set([...push.branches, ...(implicit ? [current!] : [])])]
  const defaults = targets.filter((branch) => isDefault(branch, repository))
  if (push.lease && defaults.length > 0) return `git push force-pushes ${defaults.join(", ")}, the default branch`
  const elsewhere = defaults.filter((branch) => branch !== current)
  if (elsewhere.length > 0) return `git push updates the default branch ${elsewhere.join(", ")}, which isn't checked out`
  return undefined
}
