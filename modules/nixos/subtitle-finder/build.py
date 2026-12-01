"""Write titles.json: US Prime Video and Apple TV subscription titles with their languages.

Usage: build.py OUT_DIR

JustWatch's GraphQL API lists every title included with each subscription, with
subtitle and audio languages. Its Prime languages match Prime's own detail pages,
but its Apple languages omit Chinese, so Apple titles take languages from Apple's
TV API instead. Writes OUT_DIR/titles.json and titles.json.gz, replacing them only
when the crawl looks complete.
"""
import gzip
import json
import os
import sys
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
JW = "https://apis.justwatch.com/graphql"
PAGE = 100
CAP = 1900  # JustWatch stops paging a query at about 2000 results.
FIRST_YEAR = 1900
PRIME, APPLE = "amp", "atp"  # JustWatch package short names
PRIME_LINK = "https://watch.amazon.com/detail?gti="

QUERY = """
query Titles($f: TitleFilter, $first: Int!, $after: String) {
  popularTitles(country: US, filter: $f, first: $first, after: $after, sortBy: POPULAR, sortRandomSeed: 0) {
    totalCount
    pageInfo { endCursor hasNextPage }
    edges { node {
      objectId objectType
      content(country: US, language: "en") {
        title originalReleaseYear
        genres { shortName }
        posterUrl(profile: S166, format: JPG)
        scoring { imdbScore imdbVotes tmdbPopularity }
      }
      offers(country: US, platform: WEB, filter: {packages: ["amp", "atp"], monetizationTypes: [FLATRATE]}) {
        standardWebURL audioLanguages subtitleLanguages
        package { shortName }
      }
    } }
  }
}"""

APPLE_API = "https://tv.apple.com/api/uts/v3/"
APPLE_PARAMS = {
    "caller": "web",
    "locale": "en-US",
    "pfm": "web",
    "sf": "143441",  # US storefront
    "v": "90",
    "utscf": "OjAAAAAAAAA~",
    "utsk": "6e3013c6d6fae3c2::::::235656c069bb0efb",  # anonymous web token
}
APPLE_SUBSCRIPTION = "tvs.sbd.4000"  # tvs.sbd.9001 is iTunes rent/buy

ALIASES = {"cmn": "zh", "iw": "he", "in": "id", "nb": "no"}


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def request(url, data=None, headers=None):
    err = None
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, data, {"User-Agent": UA, **(headers or {})})
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except Exception as e:  # noqa: BLE001
            err = e
            time.sleep(2 + attempt * 5)
    raise err


def jw(variables):
    body = json.dumps({"query": QUERY, "variables": variables}).encode()
    d = request(JW, body, {"Content-Type": "application/json"})
    if "errors" in d:
        raise RuntimeError(d["errors"][0].get("message"))
    time.sleep(0.3)
    return d["data"]["popularTitles"]


def walk(f, allow_truncated=False):
    """All nodes matching f, or None when there are more than one query can page through."""
    nodes, after = [], None
    while True:
        pt = jw({"f": f, "first": PAGE, "after": after})
        if after is None and pt["totalCount"] > CAP and not allow_truncated:
            return None
        nodes += [e["node"] for e in pt["edges"]]
        if not pt["edges"] or not pt["pageInfo"]["hasNextPage"]:
            return nodes
        after = pt["pageInfo"]["endCursor"]


def crawl(package):
    """Every title in a package, split by release year (then type) to stay under the paging cap."""
    base = {"packages": [package], "monetizationTypes": ["FLATRATE"]}
    todo = [(FIRST_YEAR, datetime.now().year + 2, None)]
    nodes = []
    while todo:
        lo, hi, kind = todo.pop()
        f = {**base, "releaseYear": {"min": lo, "max": hi}, **({"objectTypes": [kind]} if kind else {})}
        got = walk(f, allow_truncated=lo == hi and kind is not None)
        if got is not None:
            nodes += got
        elif lo < hi:
            mid = (lo + hi) // 2
            todo += [(lo, mid, kind), (mid + 1, hi, kind)]
        else:
            todo += [(lo, hi, "MOVIE"), (lo, hi, "SHOW")]
    log(f"{package}: {len(nodes)} titles")
    return nodes


def norm(code):
    base, _, rest = code.replace("_", "-").partition("-")
    base = ALIASES.get(base.lower(), base.lower())
    return base + ("-" + rest if rest else "")


def langs(codes):
    return sorted({norm(c) for c in codes if c})


def apple_ids(url):
    """(kind, Apple id) from a JustWatch Apple offer URL; shows link to an episode with ?showId=."""
    u = urllib.parse.urlparse(url)
    show = urllib.parse.parse_qs(u.query).get("showId")
    if show:
        return "shows", show[0]
    parts = u.path.strip("/").split("/")
    kind = {"movie": "movies", "show": "shows"}.get(parts[1] if len(parts) > 1 else "")
    return (kind, parts[-1]) if kind and parts[-1].startswith("umc.") else (None, None)


def apple_langs(kind, aid):
    q = urllib.parse.urlencode(APPLE_PARAMS, safe="~:")
    d = request(f"{APPLE_API}{kind}/{aid}?{q}")["data"]
    playables = list((d.get("playables") or {}).values()) + list(d.get("smartEpisodePlayables") or [])
    sub = [p for p in playables if p.get("channelId") == APPLE_SUBSCRIPTION] or playables
    subs, audio = set(), set()
    for p in sub:
        for field in ("subtitledLocales", "closedCaptionedLocales", "sdhLocales"):
            subs |= {l.get("locale") for l in p.get(field) or []}
        audio |= {l.get("locale") for l in p.get("audioTrackLocales") or []}
    url = (d.get("content") or {}).get("url")
    if not sub:
        return url, None, None
    return url, langs(subs), langs(audio)


def main():
    out_dir = sys.argv[1]
    nodes = {}
    for package in (PRIME, APPLE):
        for n in crawl(package):
            nodes[n["objectId"]] = n

    sets, set_index = [], {}

    def langset(codes):
        if codes is None:
            return None
        key = tuple(codes)
        if key not in set_index:
            set_index[key] = len(sets)
            sets.append(codes)
        return set_index[key]

    titles, apple_jobs = [], []
    for n in nodes.values():
        c = n.get("content") or {}
        sc = c.get("scoring") or {}
        poster = (c.get("posterUrl") or "").split("/")
        t = {
            "t": c.get("title"),
            "k": "s" if n.get("objectType") == "SHOW" else "m",
            "y": c.get("originalReleaseYear"),
            "g": [g["shortName"] for g in c.get("genres") or []],
            "i": sc.get("imdbScore"),
            "v": sc.get("imdbVotes"),
            "pop": round(sc.get("tmdbPopularity") or 0, 2),
            "p": poster[2] if len(poster) > 2 else None,
        }
        by = {}
        for o in n.get("offers") or []:
            by.setdefault(o["package"]["shortName"], []).append(o)
        if PRIME in by:
            offers = by[PRIME]
            url = offers[0]["standardWebURL"] or ""
            gti = urllib.parse.parse_qs(urllib.parse.urlparse(url).query).get("gti")
            t["prime"] = {
                "u": gti[0] if gti else url,
                "s": langset(langs(l for o in offers for l in o.get("subtitleLanguages") or [])),
                "a": langset(langs(l for o in offers for l in o.get("audioLanguages") or [])),
            }
        if APPLE in by:
            kind, aid = apple_ids(by[APPLE][0]["standardWebURL"] or "")
            if aid:
                t["apple"] = {"u": by[APPLE][0]["standardWebURL"].split("?")[0], "s": None, "a": None}
                apple_jobs.append((t, kind, aid))
        if "prime" in t or "apple" in t:
            titles.append(t)

    def fetch(job):
        t, kind, aid = job
        try:
            return job, apple_langs(kind, aid)
        except Exception as e:  # noqa: BLE001
            log(f"apple fail {t['t']} {kind}/{aid}: {e}")
            return job, None

    failed = 0
    with ThreadPoolExecutor(4) as ex:
        for (t, kind, aid), res in ex.map(fetch, apple_jobs):
            if res is None:
                failed += 1
                continue
            url, s, a = res
            if url:
                t["apple"]["u"] = url
            t["apple"]["s"], t["apple"]["a"] = langset(s), langset(a)
    log(f"apple: {len(apple_jobs)} titles, {failed} failed")

    counts = {"prime": sum("prime" in t for t in titles), "apple": len(apple_jobs)}
    path = os.path.join(out_dir, "titles.json")
    try:
        with open(path) as f:
            old = json.load(f).get("counts", {})
    except (OSError, ValueError):
        old = {}
    for k, v in counts.items():
        if v < (old.get(k) or 0) * 0.7:
            log(f"refusing to write: {k} has {v} titles, last build had {old[k]}")
            sys.exit(1)
    if failed > len(apple_jobs) * 0.2:
        log("refusing to write: too many Apple failures")
        sys.exit(1)

    titles.sort(key=lambda t: -t["pop"])
    data = json.dumps(
        {"built": datetime.now(timezone.utc).isoformat(timespec="seconds"), "counts": counts, "langsets": sets, "titles": titles},
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode()
    for name, blob in (("titles.json", data), ("titles.json.gz", gzip.compress(data, 9))):
        tmp = os.path.join(out_dir, f".{name}.tmp")
        with open(tmp, "wb") as f:
            f.write(blob)
        os.replace(tmp, os.path.join(out_dir, name))
    log(f"wrote {len(titles)} titles, {len(sets)} language sets, {len(data)} bytes")


if __name__ == "__main__":
    main()
