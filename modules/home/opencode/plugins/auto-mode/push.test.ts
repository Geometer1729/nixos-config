import assert from "node:assert/strict"
import test from "node:test"

import { parsePush, pushRisk, type Repository, words } from "./push.ts"

const repository = (current: string | undefined, defaultBranch: string | undefined): Repository => ({
  current,
  defaultBranch,
  isBranch: (name) => ["feature", "other", "main", "master"].includes(name),
})

// null for a detached HEAD or an unknown default branch.
const risk = (command: string, current: string | null = "feature", defaultBranch: string | null = "main") => {
  const push = parsePush(command)
  assert.ok(push, `${command} is a push`)
  return pushRisk(push, repository(current ?? undefined, defaultBranch ?? undefined))
}

test("words honours quotes and refuses shell syntax", () => {
  assert.deepEqual(words(`git -C "a b" push 'x y'`), ["git", "-C", "a b", "push", "x y"])
  assert.equal(words("git push $(echo x)"), undefined)
  assert.equal(words("git push 'open"), undefined)
  assert.equal(words("git push | tail"), undefined)
  assert.equal(words("git push; rm x"), undefined)
  assert.equal(words("git push &"), undefined)
})

test("words drops redirections", () => {
  assert.deepEqual(words("git push -q 2>&1"), ["git", "push", "-q"])
  assert.deepEqual(words("git push >/dev/null 2>&1"), ["git", "push"])
  assert.deepEqual(words("git push 2> /tmp/log origin x"), ["git", "push", "origin", "x"])
  assert.deepEqual(words("git push &>>log"), ["git", "push"])
  assert.deepEqual(words("git commit -F - <<'EOF'"), ["git", "commit", "-F", "-"])
  assert.deepEqual(words("echo a>b"), ["echo", "a"])
  assert.deepEqual(words("echo '2>&1'"), ["echo", "2>&1"], "quoted")
  assert.equal(words("git push >"), undefined, "a redirection without a target")
})

test("other commands aren't pushes", () => {
  assert.equal(parsePush("git status"), undefined)
  assert.equal(parsePush("echo git push"), undefined)
  assert.equal(parsePush("git pushx"), undefined)
})

test("pushing the checked-out branch is routine", () => {
  assert.equal(risk("git push"), undefined)
  assert.equal(risk("git push -q 2>&1"), undefined)
  assert.equal(risk("git push -u origin feature"), undefined)
  assert.equal(risk("git push -q -u origin HEAD 2>&1"), undefined)
  assert.equal(risk("git push origin HEAD:feature"), undefined)
  assert.equal(risk("git push --set-upstream origin feature"), undefined)
  assert.equal(risk("git push -o ci.skip origin feature"), undefined, "-o takes a value")
  assert.equal(risk("git -C ../repo push origin feature"), undefined)
  assert.equal(risk("git push origin master", "master", "master"), undefined, "even the default branch")
  assert.equal(risk("git push -q origin master 2>&1", "master", null), undefined)
  assert.equal(parsePush("git -C ../repo push")?.directory, "../repo")
  assert.equal(parsePush("git push upstream x")?.remote, "upstream")
})

test("pushing another branch that isn't the default is routine", () => {
  assert.equal(risk("git push origin HEAD:brian/x"), undefined)
  assert.equal(risk("git push origin other"), undefined)
  assert.equal(risk("git push origin feature:other"), undefined)
  assert.equal(risk("git push origin refs/heads/new"), undefined)
})

test("force-with-lease is routine off the default branch", () => {
  assert.equal(risk("git push -q --force-with-lease 2>&1"), undefined)
  assert.equal(risk("git push --force-with-lease=feature:abc origin feature"), undefined)
  assert.equal(risk("git push --force-with-lease --force-if-includes origin HEAD:other"), undefined)
  assert.match(risk("git push --force-with-lease", "main")!, /default branch/)
  assert.match(risk("git push --force-with-lease origin HEAD:main")!, /default branch/)
  assert.match(risk("git push --force-with-lease", "master", null)!, /default branch/, "main or master when unknown")
})

test("a plain force, deleting, tags or the default branch from elsewhere asks", () => {
  assert.match(risk("git push --force")!, /force/)
  assert.match(risk("git push -f origin feature")!, /force/)
  assert.match(risk("git push -uf origin feature")!, /force/)
  assert.match(risk("git push origin +feature")!, /force/)
  assert.match(risk("git push origin :feature")!, /deletes/)
  assert.match(risk("git push origin --delete old")!, /deletes/)
  assert.match(risk("git push origin main")!, /default branch main/)
  assert.match(risk("git push origin HEAD:main")!, /default branch main/)
  assert.match(risk("git push origin HEAD:trunk", "feature", "trunk")!, /default branch trunk/)
  assert.match(risk("git push --tags")!, /--tags/)
  assert.match(risk("git push origin v1.0")!, /v1\.0.*isn't a local branch/, "a tag or a branch that doesn't exist")
  assert.match(risk("git push origin refs/tags/v1")!, /tag/)
  assert.match(risk("git push origin HEAD:refs/notes/x")!, /isn't a branch/)
  assert.match(risk("git push", null)!, /detached/)
})
