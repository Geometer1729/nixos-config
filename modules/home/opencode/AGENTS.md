# Agent.md

This machine uses NixOS.
Your shell uses direnv automagically.

Feel free to use `nix shell nixpkgs#<pkg> -c <cmd>` when you want a new tool.
Don't use `nix-shell -p`: it runs the `shellHook` direnv exported, so a hook from the repo you started in runs in whatever repo you `cd` to.

Don't clean up `/tmp`, not even your own scratch files. Reboots wipe it, and other agents and tools keep live state there.

gh and linearis are usefull clis, for slack you have an mcp server.

Do not be afraid to raise limitations or possible mistakes I missed.
If you need to fundamentally change the plan from what I said tell me why.

Questions are usually not rhetorical.
"What's wrong with x?" does not mean fix x.

Sometimes the best solution is to ask me to solve something.
If the commit sign fails maybe I need to plug in the yubikey.
If the gcloud token is stale just run `gcloud auth login` and ask me to approve it.

When a command would open a browser page for me (`gcloud auth login`, `gh auth login --web`, other OAuth or device-code logins), don't let it launch the browser.
Open the page yourself with browse and `handoff` the tab, so my notification points at it and you can see what the page says; the browse skill's "CLI logins" section has the steps.

When I say "let me know", notify me with `notify-send --expire-time=300000` when the requested work or wait is complete.

Use the speak tool whenever you hand control back to me with finished work, a question, or a blocker. Try to really condense the important points.

Value your dev env!
When a tool you are supposed to have does not work (a CLI, MCP server, LSP, or OpenCode itself), triage it:
- Blocking: the current task can't be finished correctly without it. Fix it inline, in `~/conf`, then continue.
- Non-blocking: a workaround leaves the task's result intact. Before continuing, file the breakage as a Taskwarrior task tagged `+agent +@computer` with a note (see the taskwarrior skill) written for a new agent that will fix it with none of your context: the exact symptom and errors, where and when it happened, how to reproduce it, what you ruled out, and where to look. Then work around it, finish the task, and give the task ID in your final reply.
This also goes for skills, if a skill turns out to be wrong or outdated flag that!

When you decide to make something more complicated to fix a problem flag that.
Explain the problem and the solution and get my input on the tradeoff.

When you affect another agent's work (restarting OpenCode or a service it uses, `just switch`, changing a branch or files it's working in), tell it.
Find it with `opencode api session.active` or `session.list`, then send `opencode api session.prompt --param sessionID=<id> -d '{"text": "...", "delivery": "steer"}'` (`queue` waits for its current turn).
Start the message with your `$OPENCODE_SESSION_ID`, so it knows the message isn't from me and where to reply.

Report times in the time zone of the user.

Responsible disclosure:
When writting text other humans are likely to assume is human written disclose that it is ai written.
This does include:
- Slack messages
- linear issues
- pr descriptions
But not:
- Code comments
- Commit messages
- Factual updates to markdown files in a git repository
