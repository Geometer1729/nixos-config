import assert from "node:assert/strict"
import test from "node:test"

import { parsePush, pushRisk, words } from "./push.ts"

const risk = (command: string, current: string | undefined = "feature") => {
  const push = parsePush(command)
  assert.ok(push, `${command} is a push`)
  return pushRisk(push, current)
}

test("words honours quotes and refuses shell syntax", () => {
  assert.deepEqual(words(`git -C "a b" push 'x y'`), ["git", "-C", "a b", "push", "x y"])
  assert.equal(words("git push $(echo x)"), undefined)
  assert.equal(words("git push 'open"), undefined)
})

test("other commands aren't pushes", () => {
  assert.equal(parsePush("git status"), undefined)
  assert.equal(parsePush("echo git push"), undefined)
  assert.equal(parsePush("git pushx"), undefined)
})

test("pushing the checked-out branch is routine", () => {
  assert.equal(risk("git push"), undefined)
  assert.equal(risk("git push -u origin feature"), undefined)
  assert.equal(risk("git push origin HEAD"), undefined)
  assert.equal(risk("git push origin HEAD:feature"), undefined)
  assert.equal(risk("git push --set-upstream origin feature"), undefined)
  assert.equal(risk("git push -o ci.skip origin feature"), undefined, "-o takes a value")
  assert.equal(risk("git -C ../repo push origin feature"), undefined)
  assert.equal(risk("git push origin master", "master"), undefined)
  assert.equal(parsePush("git -C ../repo push")?.directory, "../repo")
})

test("rewriting, deleting or reaching past the branch asks", () => {
  assert.match(risk("git push --force")!, /force/)
  assert.match(risk("git push -f origin feature")!, /force/)
  assert.match(risk("git push -uf origin feature")!, /force/)
  assert.match(risk("git push --force-with-lease")!, /force/)
  assert.match(risk("git push origin +feature")!, /force/)
  assert.match(risk("git push origin :feature")!, /deletes/)
  assert.match(risk("git push origin --delete old")!, /deletes/)
  assert.match(risk("git push origin main")!, /main/)
  assert.match(risk("git push origin HEAD:main")!, /main/)
  assert.match(risk("git push origin feature:other")!, /other/)
  assert.match(risk("git push --tags")!, /--tags/)
  assert.match(risk("git push origin v1.0")!, /v1\.0/, "a tag or another branch")
  assert.match(risk("git push origin refs/tags/v1")!, /tag/)
  assert.match(pushRisk(parsePush("git push")!, undefined)!, /detached/)
})
