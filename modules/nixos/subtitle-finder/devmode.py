"""Keep the TV's webOS Developer Mode session alive, or the TV app gets uninstalled.

Usage: devmode.py CONFIG

CONFIG is the subtitle-finder-tv secret; its "devmodeToken" is the TV's
/var/luna/preferences/devmode_enabled. LG's Developer Mode app shows the session
counting down from 999 hours; resetting it daily keeps it near the top. Exits nonzero
when LG doesn't confirm, so the failed unit gets noticed long before the session ends.
"""
import json
import sys
import urllib.parse
import urllib.request

BASE = "https://developer.lge.com/secure/"
MIN_HOURS = 900


def call(endpoint, token):
    url = BASE + endpoint + "?" + urllib.parse.urlencode({"sessionToken": token})
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"}), timeout=60) as r:
        d = json.load(r)
    if d.get("result") != "success":
        sys.exit(f"{endpoint}: {d}")
    return d


def main():
    with open(sys.argv[1]) as f:
        token = json.load(f)["devmodeToken"]
    call("ResetDevModeSession.dev", token)
    left = call("CheckDevModeSession.dev", token).get("errorMsg", "")  # "HHH:MM:SS"
    hours = int(left.split(":")[0]) if left[:1].isdigit() else -1
    print(f"Developer Mode session: {left} left")
    if hours < MIN_HOURS:
        sys.exit(f"Reset didn't take: {left} left")


if __name__ == "__main__":
    main()
