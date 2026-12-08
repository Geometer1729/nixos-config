"""Open subtitle-finder titles in the Prime Video or Apple TV app on an LG webOS TV.

Usage: tv.py CONFIG PORT

CONFIG is a JSON file kept out of the repo (the sops secret subtitle-finder-tv):
  {"host": TV address, "key": SSAP client key, "mac": TV MAC for Wake-on-LAN (optional)}

GET  /subs/api/status          -> {"tv": true} when CONFIG exists
POST /subs/api/play  (JSON)    {"service": "prime" | "apple", "id": ...}
  prime: an amzn1.dv.gti id; apple: a https://tv.apple.com/<cc>/(movie|show)/<slug>/umc.cmc.* URL
"""
import asyncio
import json
import logging
import re
import socket
import sys

from aiohttp import web
from aiowebostv import WebOsClient

log = logging.getLogger("subtitle-finder-tv")

APPS = {
    "prime": ("amazon", re.compile(r"amzn1\.dv\.gti\.[0-9a-f-]{36}")),
    "apple": ("com.apple.appletv", re.compile(r"https://tv\.apple\.com/[a-z]{2}/(movie|show)/[^/?#\s]+/umc\.cmc\.[a-z0-9]+")),
}
# Prime opens on its profile picker every time, then continues to the title once a
# profile is chosen; OK picks the highlighted (last-used) one. An OK sent before the picker
# can take input is lost. Measured on the TV: from a closed app 5.25 s was too early and
# 6.1 s was enough; with Prime already in front, 1.5 s and 3 s both worked.
PRIME_PROFILE_DELAY = 7
PRIME_PROFILE_DELAY_OPEN = 2.5
WAKE_WAIT = 30

CONFIG_PATH = None
LOCK = asyncio.Lock()
PENDING = set()  # Prime profile picks still waiting


def config():
    with open(CONFIG_PATH) as f:
        cfg = json.load(f)
    cfg["host"], cfg["key"]  # noqa: B018  # both required
    return cfg


# HACK: current LG firmware rejects the signed manifest aiowebostv ships, so pair with an
# unsigned one (see the docstring).
# Remove when: nixpkgs' aiowebostv (1.1.1 now) pairs with this TV using its own manifest;
# the TV must then be re-paired and the key in subtitle-finder-tv replaced.
class Client(WebOsClient):
    """Pairs with an unsigned manifest.

    Current LG firmware rejects the signed manifest that client libraries ship
    ("403 Pairing rejected: blacklisted certificate detected") but accepts an unsigned
    one whose permissions the on-screen prompt grants. The key only works with the
    manifest it was issued for, so this must stay as it was when the TV was paired.
    """

    def registration_msg(self):
        msg = super().registration_msg()
        m = msg["payload"]["manifest"]
        signed = m.pop("signed", {})
        m.pop("signatures", None)
        m["permissions"] = sorted(set(m.get("permissions", [])) | set(signed.get("permissions", [])))
        m["appId"] = "subtitle-finder"
        m["vendorId"] = "subtitle-finder"
        m.setdefault("localizedAppNames", {})[""] = "Subtitle finder"
        msg["payload"]["pairingType"] = "PROMPT"
        return msg

    async def get_software_info(self):
        try:
            return await super().get_software_info()
        except Exception:  # noqa: BLE001  # needs the signed manifest's permissions
            return {}


def wake(mac):
    payload = bytes.fromhex("ff" * 6 + mac.replace(":", "").replace("-", "") * 16)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.sendto(payload, ("255.255.255.255", 9))


async def connect(cfg):
    """A connected client, waking the TV first if it doesn't answer."""
    loop = asyncio.get_running_loop()
    deadline = None
    while True:
        c = Client(cfg["host"], cfg["key"], connect_timeout=5)
        try:
            await c.connect()
            return c
        except Exception as e:  # noqa: BLE001
            await c.disconnect()
            if not cfg.get("mac"):
                raise web.HTTPBadGateway(text=f"Couldn't reach the TV ({e.__class__.__name__}). Is it on?") from e
            if deadline is None:
                log.info("TV unreachable (%r); sending Wake-on-LAN", e)
                deadline = loop.time() + WAKE_WAIT
            elif loop.time() > deadline:
                raise web.HTTPBadGateway(text="The TV didn't wake up. Turn it on and try again.") from e
            wake(cfg["mac"])
            await asyncio.sleep(2)


async def play(service, content_id):
    cfg = config()
    app_id, _ = APPS[service]
    for task in list(PENDING):  # a newer request wins; don't press OK in its app
        task.cancel()
    async with LOCK:
        c = await connect(cfg)
        try:
            if not c.tv_state.is_on:
                await c.power_on()
                await asyncio.sleep(3)
            was_open = c.tv_state.current_app_id == app_id
            await c.launch_app_with_content_id(app_id, content_id)
        except Exception:
            await c.disconnect()
            raise
    log.info("opened %s %s (app was %s)", service, content_id, "open" if was_open else "closed")
    if service == "prime":
        delay = PRIME_PROFILE_DELAY_OPEN if was_open else PRIME_PROFILE_DELAY
        PENDING.add(task := asyncio.create_task(pick_profile(c, delay)))
        task.add_done_callback(PENDING.discard)
    else:
        await c.disconnect()


async def pick_profile(c, delay):
    try:
        await asyncio.sleep(delay)
        async with LOCK:
            await c.button("ENTER")
    except asyncio.CancelledError:
        pass
    except Exception:  # noqa: BLE001
        log.exception("profile pick failed")
    finally:
        await c.disconnect()


async def status(request):
    try:
        config()
    except (OSError, ValueError, KeyError):
        return web.json_response({"tv": False})
    return web.json_response({"tv": True})


async def play_handler(request):
    # Requiring JSON makes a cross-site form post need a CORS preflight, which this never grants.
    if request.content_type != "application/json":
        raise web.HTTPUnsupportedMediaType(text="Send JSON.")
    try:
        body = await request.json()
        service, content_id = body["service"], body["id"]
        ok = service in APPS and isinstance(content_id, str) and APPS[service][1].fullmatch(content_id)
    except (ValueError, KeyError, TypeError):
        ok = False
    if not ok:
        raise web.HTTPBadRequest(text="Unknown service or title id.")
    try:
        await play(service, content_id)
    except web.HTTPException:
        raise
    except (OSError, ValueError, KeyError) as e:
        log.exception("config")
        raise web.HTTPServiceUnavailable(text="The TV isn't set up on the server.") from e
    except Exception as e:  # noqa: BLE001
        log.exception("play failed")
        raise web.HTTPBadGateway(text=f"The TV refused: {e}") from e
    return web.json_response({"ok": True})


def main():
    global CONFIG_PATH
    CONFIG_PATH, port = sys.argv[1], int(sys.argv[2])
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    app = web.Application(client_max_size=4096)
    app.router.add_get("/subs/api/status", status)
    app.router.add_post("/subs/api/play", play_handler)
    web.run_app(app, host="127.0.0.1", port=port, print=None)


if __name__ == "__main__":
    main()
