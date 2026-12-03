import { Plugin, Worktree } from "@opencode/plugin"

import { create, GitError, list, remove, type Tools } from "./git.ts"

// OpenCode's worktrees (the worktree tools, /api/worktree, opencode-start's
// ticket and PR routes) are created by this strategy: on a branch named after
// the worktree, from a fresh origin, with the source checkout's .env files and
// direnv approvals. Location and naming stay OpenCode's. Registering it
// replaces the built-in Git strategy for new worktrees; existing ones keep
// their recorded owner for removal.

const operation = <T>(promise: Promise<T>) => promise.catch((error: unknown) => {
  if (error instanceof GitError) {
    throw new Worktree.OperationError({ message: error.message, forceRequired: error.forceRequired })
  }
  throw error
})

export default Plugin.define({
  id: "local.worktrees",
  async setup(context) {
    const { git, direnv } = context.options
    if (typeof git !== "string") throw new Error("local.worktrees needs the git option")
    const tools: Tools = {
      git,
      ...(typeof direnv === "string" ? { direnv } : {}),
      warn: (message) => console.error("OpenCode worktrees:", message),
    }
    await context.worktree.transform((editor) => {
      editor.add({
        id: "local.git-branch",
        create: (input, { signal }) => operation(create(tools, input, signal)),
        remove: (input, { signal }) => operation(remove(tools, input, signal)),
        list: (source, { signal }) => operation(list(tools, source, signal)),
      })
    })
  },
})
