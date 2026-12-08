// HACK: OpenCode knows no "auto" effect and its evaluate hook doesn't say which
// rule made it ask, so the plugin keeps its own copy of the permission rules
// from modules/home/opencode/permissions.nix, as written (their effect may be
// "auto", which Nix hands OpenCode as "ask"), and re-implements OpenCode's
// matching to tell which of OpenCode's asks it may classify.
// Upstream: anomalyco/opencode#37564
// Remove when: OpenCode accepts an "auto" effect, or its permission evaluate event names the rule that matched.

export type Effect = "allow" | "ask" | "deny" | "auto"

export interface Rule {
  readonly action: string
  readonly resource: string
  readonly effect: Effect
  /** Shown in the approval prompt when this rule makes OpenCode ask. */
  readonly reason?: string
}

const effects = new Set<string>(["allow", "ask", "deny", "auto"])

export const parseRules = (value: unknown): Rule[] => {
  if (!Array.isArray(value)) throw new Error("auto-mode needs the rules option: a list of permission rules")
  return value.map((rule, index) => {
    const { action, resource, effect, reason } = (rule ?? {}) as Record<string, unknown>
    if (typeof action !== "string" || typeof resource !== "string" || typeof effect !== "string" || !effects.has(effect)) {
      throw new Error(`auto-mode rule ${index} is not {action, resource, effect}`)
    }
    return {
      action,
      resource,
      effect: effect as Effect,
      ...(typeof reason === "string" ? { reason } : {}),
    }
  })
}

const escape = (character: string) => character.replace(/[.+^${}()|[\]\\/]/g, "\\$&")

// OpenCode's whole-value wildcards: `*` is any run of characters including `/`,
// `?` is one character, everything else is literal. A shell pattern ending in
// " *" also matches the command without arguments.
const compile = (pattern: string, shell: boolean) => {
  const body = [...pattern].map((character) =>
    character === "*" ? "[\\s\\S]*" : character === "?" ? "[\\s\\S]" : escape(character)).join("")
  const optionalArguments = shell && pattern.endsWith(" *")
    ? `|${[...pattern.slice(0, -2)].map((character) =>
      character === "*" ? "[\\s\\S]*" : character === "?" ? "[\\s\\S]" : escape(character)).join("")}`
    : ""
  return new RegExp(`^(?:${body}${optionalArguments})$`)
}

const cache = new Map<string, RegExp>()
export const matches = (pattern: string, value: string, shell = false) => {
  const key = `${shell ? "s" : "p"}\0${pattern}`
  let expression = cache.get(key)
  if (!expression) {
    expression = compile(pattern, shell)
    cache.set(key, expression)
  }
  return expression.test(value)
}

/** The last rule matching this action and resource: OpenCode's verdict, before agent rules and saved approvals. */
export const lastMatch = (rules: readonly Rule[], action: string, resource: string): Rule | undefined => {
  const shell = action === "shell"
  for (let index = rules.length - 1; index >= 0; index--) {
    const rule = rules[index]!
    if (matches(rule.action, action) && matches(rule.resource, resource, shell)) return rule
  }
  return undefined
}

export type Verdict =
  /** Some resource asks by an explicit rule (or one this plugin doesn't know): leave the prompt. */
  | { readonly kind: "ask"; readonly reasons: readonly string[] }
  /** Every resource OpenCode asks about is "auto": the plugin decides. */
  | { readonly kind: "auto"; readonly resources: readonly string[] }

/**
 * Which resources made OpenCode ask, and whether all of them are "auto". A
 * resource an allow rule covers needs no decision; one that no rule here
 * covers (OpenCode's own defaults, such as reading .env files) stays an ask.
 */
export const verdict = (rules: readonly Rule[], action: string, resources: readonly string[]): Verdict => {
  const auto: string[] = []
  const reasons: string[] = []
  let ask = false
  for (const resource of resources) {
    const rule = lastMatch(rules, action, resource)
    if (rule?.effect === "allow") continue
    if (rule?.effect === "auto") {
      auto.push(resource)
      continue
    }
    ask = true
    if (rule?.reason) reasons.push(rule.reason)
  }
  // Nothing here asked, so the ask came from rules this copy doesn't hold
  // (an agent's own rules, a project's config): leave it to the user.
  return ask || auto.length === 0 ? { kind: "ask", reasons: [...new Set(reasons)] } : { kind: "auto", resources: auto }
}
