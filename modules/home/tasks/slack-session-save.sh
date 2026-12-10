# Usage: slack-session-save [repo]
# Copies the Slack desktop app's session (the xoxc token and the d cookie) into
# the sops secrets for the Slack To-dos import (task-import on workstations). Run it
# where the desktop app is signed in when the import fails with invalid_auth,
# then commit and deploy workstations. repo defaults to ~/conf.

repo=${1:-$HOME/conf}
secrets=$repo/modules/nixos/secrets/workstations.yaml
slack=$HOME/.config/Slack
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Copies, because the running app holds the LevelDB lock and the cookie database.
cp -r "$slack/Local Storage/leveldb" "$scratch/leveldb"
rm -f "$scratch/leveldb/LOCK"
cp "$slack/Cookies" "$scratch/cookies"

python3 -I - "$scratch" <<'PY'
import hashlib, json, pathlib, sqlite3, sys
import plyvel
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

scratch = pathlib.Path(sys.argv[1])

db = plyvel.DB(str(scratch / "leveldb"))
config = next(v for k, v in db if k.endswith(b"localConfig_v2"))
# Chromium prefixes stored strings with 0 for UTF-16 or 1 for Latin-1.
config = config[1:].decode("utf-16-le" if config[0] == 0 else "latin-1")
teams = json.loads(config)["teams"]
if len(teams) != 1:
    sys.exit(f"expected one signed-in workspace, found {len(teams)}")
token = next(iter(teams.values()))["token"]

cookies = sqlite3.connect(scratch / "cookies")
(value,) = cookies.execute(
    "select encrypted_value from cookies where host_key = '.slack.com' and name = 'd'"
).fetchone()
if value[:3] != b"v10":
    sys.exit(f"unsupported cookie encryption {value[:3]!r}")
# v10 is Chromium's fixed Linux key, used when no keyring is available.
key = hashlib.pbkdf2_hmac("sha1", b"peanuts", b"saltysalt", 1, 16)
decryptor = Cipher(algorithms.AES(key), modes.CBC(b" " * 16)).decryptor()
cookie = decryptor.update(value[3:]) + decryptor.finalize()
cookie = cookie[: -cookie[-1]]
# Newer Chromium prepends a SHA-256 of the host.
if not cookie.startswith(b"xoxd-"):
    cookie = cookie[32:]

(scratch / "token.json").write_text(json.dumps(token))
(scratch / "cookie.json").write_text(json.dumps(cookie.decode()))
PY

if ! curl -sSf https://slack.com/api/auth.test \
  -H "Authorization: Bearer $(jq -r . "$scratch/token.json")" \
  -H "Cookie: d=$(jq -r . "$scratch/cookie.json")" | jq -e .ok >/dev/null; then
  echo "Slack rejected the desktop app's session; sign in to the Slack app and retry" >&2
  exit 1
fi

SOPS_AGE_KEY=$(pass show nixos/sops-age/admin)
export SOPS_AGE_KEY
sops set --value-file "$secrets" '["slack_session_token"]' "$scratch/token.json"
sops set --value-file "$secrets" '["slack_session_cookie"]' "$scratch/cookie.json"
echo "Saved the Slack session to $secrets; commit and switch workstations" >&2
