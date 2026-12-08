"""Parse HACK: comment blocks for `hacks`.

Reads `git grep -n` hits (path:line:text) on stdin; the environment says what
to print. See hacks.sh for the marker format.
"""
import json
import os
import re
import subprocess
import sys

repo = os.environ["REPO"]
comment = re.compile(r"^(\s*)(#|//|--|<!--)\s?(.*?)(\s*-->)?\s*$")
field = re.compile(r"^(HACK|Upstream|Remove when):\s*(.*)$")
github_ref = re.compile(r"(?:https://github\.com/)?([\w.-]+/[\w.-]+)(?:#|/(?:issues|pull)/)(\d+)")


def block(path, start):
    """The HACK block's fields: same indent and comment syntax as its first line.

    A field runs until the next field, an empty comment line or the block's end.
    """
    with open(os.path.join(repo, path), encoding="utf-8") as f:
        lines = f.read().splitlines()
    first = comment.match(lines[start - 1])
    indent, mark = first.group(1), first.group(2)
    fields, current = {}, None
    for i, raw in enumerate(lines[start - 1:]):
        if mark == "<!--" and i > 0:
            # An HTML comment's later lines have no prefix; it ends at -->.
            text, closed = raw.split("-->")[0].strip(), "-->" in raw
        else:
            m = comment.match(raw)
            if not m or m.group(1) != indent or m.group(2) != mark:
                break
            text, closed = m.group(3).strip(), bool(m.group(4))
        f = field.match(text)
        if f:
            current = f.group(1)
            fields[current] = f.group(2)
        elif not text:
            current = None
        elif current:
            fields[current] += " " + text
        if mark == "<!--" and closed:
            break
    return fields


def upstream_states(text):
    states = []
    for owner_repo, number in github_ref.findall(text or ""):
        try:
            out = subprocess.run(
                ["gh", "api", f"repos/{owner_repo}/issues/{number}", "--jq",
                 '[.state, .state_reason // "", .pull_request.merged_at // ""] | @tsv'],
                capture_output=True, text=True, check=True).stdout.rstrip("\n").split("\t")
            state = out[0]
            if out[2]:
                state = "merged " + out[2][:10]
            elif out[1] and out[1] != state:
                state += f" ({out[1]})"
        except subprocess.CalledProcessError as e:
            state = "lookup failed: " + (e.stderr.strip().splitlines() or ["?"])[-1]
        states.append({"ref": f"{owner_repo}#{number}", "state": state})
    return states


hacks, problems = [], []
for hit in sys.stdin:
    path, line, _ = hit.split(":", 2)
    fields = block(path, int(line))
    hack = {
        "file": path,
        "line": int(line),
        "hack": fields.get("HACK", ""),
        "upstream": fields.get("Upstream"),
        "remove_when": fields.get("Remove when"),
    }
    if not hack["remove_when"]:
        problems.append(f'{path}:{line}: no "Remove when:" in the HACK comment block')
    if os.environ["FETCH"] == "1":
        hack["upstream_state"] = upstream_states(hack["upstream"])
    hacks.append(hack)

for p in problems:
    print(p, file=sys.stderr)
if os.environ["CHECK"] == "1":
    print(f"{len(hacks)} hacks, {len(problems)} malformed", file=sys.stderr)
elif os.environ["JSON"] == "1":
    json.dump(hacks, sys.stdout, indent=2)
    print()
else:
    for h in hacks:
        print(f"{h['file']}:{h['line']}: {h['hack']}")
        if h["upstream"]:
            states = ", ".join(f"{s['ref']} {s['state']}" for s in h.get("upstream_state", []))
            print(f"  upstream: {h['upstream']}" + (f" [{states}]" if states else ""))
        print(f"  remove when: {h['remove_when'] or 'MISSING'}")
sys.exit(1 if problems else 0)
