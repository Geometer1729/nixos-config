---
name: browse
description: Drive the user's Brave through the browse MCP server (`tools.browse.*`). Load before the first browse call; it lists the traps agents on this machine keep hitting and the cleanup that doesn't close other agents' tabs.
---

# browse

The browse MCP instructions cover the basics: tabs are the handle, `navigate`
without `tab` opens one, `handoff` waits for the user. These are the traps on
top of them. browse 0.1 replaced sessions with tabs; advice that mentions
`session_new` or `session_delete` is from the old version.

## Parameters

Check a signature with `search({ namespace: "browse" })` before guessing a
parameter name.

- `handoff` takes `timeoutSeconds` (default 600). Give it 1800 when the user
  may be away. If it times out, start a new one.
<!-- HACK: browse doesn't record which agent opened a tab or waits in a
handoff, so the notifications plugin (plugins/notifications/browser.ts) finds
the agent by the tab id or message in its running call's text.
Remove when: `browse tabs` reports the client or session waiting in each handoff. -->
- Write the `tab` in a `handoff` call as a literal (`tab: 1651470557` or
  `tab: "work-mail"`), and its `message` as a literal sentence. The desktop
  notification finds the waiting agent by either one in the running call.

## Tabs

- Give every tab you open the same `group` label, unique to your task
  (`tabs` with `action: "new"`, `group`). It's how you close them at the end
  without touching other agents' tabs.
- An `allowedOrigins` list breaks SSO: "Continue with Google" passes through
  `accounts.google.com` and the site's own OIDC host, and a blocked redirect
  just spins. Leave it off until the user has signed in.
- Agent tabs close after 10 minutes untouched. Open a tab with
  `keepOpen: true` when the user may take longer, or expect `about:blank` or a
  missing tab and navigate again.
- When the user must act in a tab, use `handoff`: it keeps the tab open while
  it waits. A tab you only mention in chat can close under the user.
- Under this Nix install `browse status` reports "Setup: not installed" and no
  MCP config; both are expected.

## CLI logins

For a command that opens a login or approval page (`gcloud auth login`,
`gh auth login --web`, OAuth and device-code logins):

1. Start it in the background with `BROWSER=echo`, its output in a scratch
   file: `BROWSER=echo gcloud auth login > <scratch>/login.log 2>&1`. gcloud
   and gh honour `$BROWSER` and print the URL instead of opening Brave.
   `xdg-open` ignores it here (Brave's URL handler wins), so for a CLI that
   calls `xdg-open` use its no-browser flag instead. Avoid flags that make it
   wait for a pasted code, like gcloud's `--no-launch-browser`: the shell tool
   can't type into a running command.
2. Read the URL from the log and `navigate` to it with a `group` and
   `keepOpen: true`. Snapshot it: you can see which account it offers.
3. `handoff` the tab with what to approve, naming the account. A localhost
   redirect (gcloud's `localhost:8085`) reaches the waiting command, since
   Brave runs on this machine.
4. When `handoff` returns, read the log to confirm the command finished
   (gcloud prints `You are now logged in as [...]`), then close your group.

## Page requests

Use the `eval` tool to `fetch` with the page's cookies. A strict CSP
(`connect-src`, or `default-src 'none'`) makes that throw
`TypeError: Failed to fetch`; then capture what the page loads itself:
`network` `action: "start"`, the navigation or click, then `action: "stop"`.
Its exchanges have the status and request and response headers, with
credentials redacted; only JSON, form and multipart bodies come back, never
HTML, PDFs or images.

Don't click download links or navigate to an attachment URL: Brave asks
where to save it, which opens a file chooser in front of Brian. For those,
use `curl` from the shell when the URL needs no login, or ask Brian.

## Cleanup

Finish with `tabs` `action: "close"` and your `group`, or the `tab` ids you
opened. A tab the user lent goes back to them instead of closing.
