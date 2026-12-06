// `git push` is judged without the model: pushing the checked-out branch is
// routine, anything that rewrites, deletes or reaches past that branch asks.

/** Splits a simple command into words, honouring quotes. Undefined when it isn't simple. */
export const words = (command: string): string[] | undefined => {
  const result: string[] = []
  let current = ""
  let started = false
  let quote: "'" | '"' | undefined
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
      if (started) result.push(current)
      current = ""
      started = false
    } else if ("|&;<>()$`".includes(character)) {
      return undefined
    } else {
      current += character
      started = true
    }
  }
  if (quote) return undefined
  if (started) result.push(current)
  return result
}

export interface Push {
  /** The directory `-C` names, relative to the session's. */
  readonly directory?: string
  /** Why it asks, when it does. */
  readonly risk?: string
  /** Branches it updates; empty for the current branch's upstream. */
  readonly branches: readonly string[]
  /** Pushes HEAD explicitly, which resolves to the current branch. */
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
    if (token.startsWith("--force") || (!token.startsWith("--") && token.slice(1).includes("f"))) {
      risks.push("force-pushes, which can overwrite commits on the remote")
    } else if (token === "--delete" || (!token.startsWith("--") && token.slice(1).includes("d"))) {
      risks.push("deletes a branch or tag on the remote")
    } else if (token === "--mirror" || token === "--all" || token === "--branches" || token === "--tags" || token === "--prune") {
      risks.push(`pushes more than the current branch (${token})`)
    }
  }
  const branches: string[] = []
  let head = false
  for (const refspec of positional.slice(1)) {
    if (refspec.startsWith("+")) risks.push("force-pushes a refspec, which can overwrite commits on the remote")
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
    if (colon === -1 && source === "HEAD") {
      head = true
      continue
    }
    if (target.startsWith("refs/tags/") || (colon === -1 && source.startsWith("refs/tags/"))) {
      risks.push(`pushes the tag ${target}`)
      continue
    }
    branches.push(target.replace(/^refs\/heads\//, ""))
    if (colon !== -1 && source !== "HEAD" && source.replace(/^refs\/heads\//, "") !== target.replace(/^refs\/heads\//, "")) {
      risks.push(`pushes ${source} to a differently named branch ${target}`)
    }
  }
  return {
    ...(directory === undefined ? {} : { directory }),
    ...(risks.length > 0 ? { risk: [...new Set(risks)].join("; ") } : {}),
    branches,
    head,
  }
}

/** Why a push needs approval, or undefined when it only updates the checked-out branch. */
export const pushRisk = (push: Push, current: string | undefined): string | undefined => {
  if (push.risk) return `git push ${push.risk}`
  if (!current && (push.head || push.branches.length === 0)) return "git push from a detached HEAD"
  const other = push.branches.filter((branch) => branch !== current)
  if (other.length > 0) return `git push updates ${other.join(", ")}, not the checked-out branch ${current ?? "(detached)"}`
  return undefined
}
