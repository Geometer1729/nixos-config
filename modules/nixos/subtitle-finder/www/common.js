// Shared by the phone page (index.html) and the TV app page (tv.html).
"use strict";
const SF = (() => {
  const GENRES = {
    act: "Action & Adventure", ani: "Animation", cmy: "Comedy", crm: "Crime", doc: "Documentary", drm: "Drama",
    eur: "Made in Europe", fml: "Kids & Family", fnt: "Fantasy", hrr: "Horror", hst: "History", msc: "Music & Musical",
    rly: "Reality TV", rma: "Romance", scf: "Science fiction", spt: "Sport", trl: "Mystery & Thriller",
    war: "War & Military", wsn: "Western",
  };
  const NAMES = {
    af: "Afrikaans", am: "Amharic", ar: "Arabic", az: "Azerbaijani", be: "Belarusian", bg: "Bulgarian", bn: "Bangla",
    ca: "Catalan", cs: "Czech", da: "Danish", de: "German", el: "Greek", en: "English", es: "Spanish", et: "Estonian",
    eu: "Basque", fa: "Persian", fi: "Finnish", fr: "French", ga: "Irish", gl: "Galician", gu: "Gujarati", haw: "Hawaiian",
    he: "Hebrew", hi: "Hindi", hr: "Croatian", hu: "Hungarian", hy: "Armenian", id: "Indonesian", is: "Icelandic",
    it: "Italian", ja: "Japanese", ka: "Georgian", kk: "Kazakh", km: "Khmer", kn: "Kannada", ko: "Korean", ky: "Kyrgyz",
    lb: "Luxembourgish", lt: "Lithuanian", lv: "Latvian", mk: "Macedonian", ml: "Malayalam", mn: "Mongolian", mr: "Marathi",
    ms: "Malay", my: "Burmese", ne: "Nepali", nl: "Dutch", nn: "Norwegian Nynorsk", no: "Norwegian", pa: "Punjabi",
    pl: "Polish", pt: "Portuguese", ro: "Romanian", ru: "Russian", sk: "Slovak", sl: "Slovenian", sq: "Albanian",
    sr: "Serbian", sv: "Swedish", sw: "Swahili", ta: "Tamil", te: "Telugu", th: "Thai", tl: "Tagalog", tr: "Turkish",
    uk: "Ukrainian", ur: "Urdu", uz: "Uzbek", vi: "Vietnamese", yue: "Cantonese", zh: "Chinese",
  };
  const VARIANTS = {
    Hans: "Simplified", Hant: "Traditional", US: "US", "419": "Latin America", ES: "Spain", CA: "Canada", FR: "France",
    BR: "Brazil", BE: "Belgium",
  };
  // tvId: what the TV server accepts for that service (see tv.py).
  const SERVICES = {
    prime: { name: "Prime Video", url: u => (u.startsWith("http") ? u : "https://watch.amazon.com/detail?gti=" + u),
             tvId: /^amzn1\.dv\.gti\.[0-9a-f-]{36}$/ },
    apple: { name: "Apple TV", url: u => u,
             tvId: /^https:\/\/tv\.apple\.com\/[a-z]{2}\/(movie|show)\/[^/?#\s]+\/umc\.cmc\.[a-z0-9]+$/ },
  };

  const base = c => c.split("-")[0];
  const english = Intl.DisplayNames ? new Intl.DisplayNames(["en"], { type: "language" }) : null;
  function langName(c) {
    if (english) { try { return english.of(c); } catch (e) {} }
    const [b, ...rest] = c.split("-");
    const variant = rest.map(r => VARIANTS[r] || r).join(", ");
    return (NAMES[b] || b) + (variant ? ` (${variant})` : "");
  }
  function nativeName(c) {
    try { return Intl.DisplayNames ? new Intl.DisplayNames([c], { type: "language" }).of(c) : ""; } catch (e) { return ""; }
  }
  const fold = s => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
  const genreName = g => GENRES[g] || g;

  const data = { titles: [], langsets: [], bases: [], built: "", languages: [], genres: [], tv: false };

  // Loads titles.json and whether the server can open titles on the TV.
  async function load() {
    const r = await fetch("titles.json", { cache: "no-cache" });
    if (!r.ok) throw new Error(`Couldn't load titles.json: ${r.status} ${r.statusText}`);
    const d = await r.json();
    data.built = new Date(d.built).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
    data.langsets = d.langsets;
    data.bases = d.langsets.map(s => new Set(s.map(base)));
    data.titles = d.titles;
    const counts = new Map(), genres = new Set();
    for (const t of data.titles) {
      t.folded = fold(t.t || "");
      t.g.forEach(g => genres.add(g));
      const seen = new Set();
      for (const s of Object.keys(SERVICES)) {
        const o = t[s];
        if (!o) continue;
        for (const i of [o.s, o.a]) if (i != null) data.bases[i].forEach(b => seen.add(b));
      }
      seen.forEach(b => counts.set(b, (counts.get(b) || 0) + 1));
    }
    data.languages = [...counts.keys()].map(c => {
      const name = langName(c), native = nativeName(c);
      return { code: c, name, label: native && native !== name ? `${name} · ${native}` : name };
    }).sort((a, b) => a.name.localeCompare(b.name));
    data.genres = [...genres].sort((a, b) => genreName(a).localeCompare(genreName(b)));
    try {
      const s = await fetch("api/status");
      data.tv = s.ok && (await s.json()).tv === true;
    } catch (e) {}
    return data;
  }

  // Language codes on a service's offer that count for the mode (s, a or sa).
  function codes(o, mode) {
    const out = [];
    if (mode !== "a" && o.s != null) out.push(...data.langsets[o.s]);
    if (mode !== "s" && o.a != null) out.push(...data.langsets[o.a]);
    return out;
  }

  function matches(o, st) {
    if (!o) return false;
    if (!st.lang) return true;
    return (st.mode !== "a" && o.s != null && data.bases[o.s].has(st.lang)) ||
           (st.mode !== "s" && o.a != null && data.bases[o.a].has(st.lang));
  }

  // Whether service s counts for title t under the filters.
  const offered = (t, s, st) => matches(t[s], st) && (!st.svc || st.svc === s);

  // Titles matching the filters: q, lang, mode, svc, k (m/s), g, y (from year), i (min IMDb), sort.
  function filter(st) {
    const q = fold((st.q || "").trim()), y = +st.y || 0, imdb = +st.i || 0;
    const svcs = st.svc ? [st.svc] : Object.keys(SERVICES);
    const out = data.titles.filter(t =>
      (!st.k || t.k === st.k) && (!st.g || t.g.includes(st.g)) && (!y || (t.y || 0) >= y) &&
      (!imdb || (t.i || 0) >= imdb) && (!q || t.folded.includes(q)) && svcs.some(s => matches(t[s], st)));
    if (st.sort === "imdb") out.sort((a, b) => (b.i || 0) - (a.i || 0) || (b.v || 0) - (a.v || 0));
    else if (st.sort === "new") out.sort((a, b) => (b.y || 0) - (a.y || 0) || b.pop - a.pop);
    return out;
  }

  // Names of the chosen language's variants on service s, e.g. "Simplified Chinese, Traditional Chinese".
  function variants(t, s, st) {
    return [...new Set(codes(t[s], st.mode).filter(c => base(c) === st.lang).map(langName))].join(", ");
  }

  const meta = t => [t.y, t.k === "s" ? "Show" : "Movie", t.i ? `IMDb ${t.i.toFixed(1)}` : null].filter(Boolean).join(" · ");
  const poster = (t, size) => t.p ? `https://images.justwatch.com/poster/${t.p}/${size}/p.jpg` : null;
  const playable = (t, s) => data.tv && !!t[s] && SERVICES[s].tvId.test(t[s].u);

  // Opens title t in service s on the TV; throws with the server's message on failure.
  async function play(t, s) {
    const r = await fetch("api/play", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ service: s, id: t[s].u }),
    });
    if (r.ok) return;
    // tv.py answers in plain text; anything else (an nginx error page) gets the status instead.
    const plain = (r.headers.get("content-type") || "").startsWith("text/plain");
    throw new Error((plain && (await r.text())) || `The TV server answered ${r.status} ${r.statusText}.`);
  }
  const playingMessage = (t, s) => s === "prime"
    ? `Opening ${t.t} in Prime Video. It picks your profile after a few seconds.`
    : `Opened ${t.t} in Apple TV.`;

  function el(tag, attrs, ...kids) {
    const e = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) if (v != null) e.setAttribute(k, v);
    for (const k of kids) if (k != null) e.append(k);
    return e;
  }

  return {
    SERVICES, data, load, filter, matches, offered, variants, codes, langName, genreName, meta, poster, playable, play,
    playingMessage, el,
  };
})();
