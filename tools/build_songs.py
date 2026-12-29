"""Baut songs.json für die Songvorschläge.

Quellen:
- tools/songs_seed.txt: von Hand nach Stimmung sortierte Auswahl
- Apple Music Charts (rss.marketingtools.apple.com): tagesaktuelle Plätze für Deutschland und die USA
- iTunes Search API: Cover, Hörprobe, Link. Höchstens etwa 20 Anfragen pro Minute, deshalb mit Pause und Zwischenspeicher
- LRCLIB: Zeitstempel, um den Refrain zu finden. Gespeichert wird nur die Sekunde, nie ein Liedtext.
"""
import json, os, re, sys, time, unicodedata, urllib.parse, urllib.request
from collections import defaultdict

UA = "LarpCam/4.1 (https://github.com/noahschaefer44-wq/larpcam)"
# Hochzählen, wenn sich die Refrain-Suche ändert: dann werden alle Stellen neu berechnet
CHORUS = 2
GENRE = {"Dance": "party nacht", "Electronic": "party nacht", "Hip-Hop/Rap": "selbstbewusst auto nacht stadt",
         "Deutscher Hip-Hop/Rap": "selbstbewusst auto nacht stadt", "R&B/Soul": "liebe nacht drinnen", "Latin": "sommer party strand",
         "Country": "natur auto sonnenuntergang", "Alternative": "vertraeumt stadt", "Rock": "konzert auto", "Pop": "selfie freunde",
         "Schlager": "party freunde", "Holiday": "weihnachten", "Christmas": "weihnachten"}


def get(url, tries=3):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=25) as r:
                return json.load(r)
        except Exception as e:
            print("  Versuch", i + 1, str(e)[:90], url[:110], file=sys.stderr)
            time.sleep(8 * (i + 1))
    return None


def norm(s):
    s = unicodedata.normalize("NFKD", s.lower().replace("ß", "ss"))
    s = "".join(c for c in s if not unicodedata.combining(c))
    s = re.sub(r"\((feat|with|mit)[^)]*\)|\[[^\]]*\]", " ", s)
    s = re.sub(r"\(?\d{4} remaster(ed)?\)?|\(?remastered( \d{4})?\)?", " ", s)
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def names(artist):
    return [norm(a) for a in re.split(r",|&| x | und |/", artist) if norm(a)]


BAD = re.compile(r"karaoke|tribute|instrumental|cover|sped|slowed|nightcore|8.?bit|made famous|live|remix|acoustic|lullaby", re.I)


def match(results, artist, title):
    want, t = names(artist), norm(title)
    best = None
    for r in results:
        if not r.get("previewUrl") or not r.get("trackId"):
            continue
        have, ht = norm(r.get("artistName", "")), norm(r.get("trackName", ""))
        if not any(w in have for w in want) or not (ht == t or ht.startswith(t) or t.startswith(ht)):
            continue
        extra = BAD.search(r["trackName"] + " " + r.get("collectionName", "")) and not BAD.search(title)
        score = (0 if extra else 2) + (1 if ht == t else 0) + (0.5 if have == norm(artist) else 0)
        if best is None or score > best[0]:
            best = (score, r)
    return best[1] if best and best[0] >= 1.5 else None


def chorus(lrc, title, length=15.0):
    """Sekunde, an der der Refrain das erste Mal beginnt: die Stelle, deren Zeilen im Lied am häufigsten wiederkehren."""
    lines = []
    for raw in lrc.splitlines():
        m = re.match(r"\[(\d+):(\d+(?:\.\d+)?)\]\s*(.*)", raw)
        if m and norm(m[3]):
            lines.append((int(m[1]) * 60 + float(m[2]), norm(m[3])))
    if len(lines) < 8:
        return None
    where = defaultdict(list)
    for s, l in lines:
        where[l].append(s)
    # Wiederholung direkt hintereinander zählt nicht, der Refrain kommt später noch einmal
    weight = {l: sum(1 for a in ts if all(abs(a - b) > 20 for b in ts if b < a)) - 1 for l, ts in where.items()}
    if max(weight.values()) < 1:
        return None
    tn, rated = norm(title), []
    for s, l in lines:
        if weight[l] < 1:
            continue
        block = [x for x in lines if s <= x[0] < s + length]
        v = sum(min(weight[x[1]], 3) for x in block) / max(3, len(block)) + (0.6 if any(tn and tn in x[1] for x in block) else 0)
        rated.append((v, s))
    if not rated:
        return None
    # Der Schluss wiederholt den Refrain oft am dichtesten, gesucht ist aber die erste fast gleich gute Stelle
    top = max(v for v, _ in rated)
    first = min(s for v, s in rated if v >= top * 0.8)
    return round(first, 1) if first < lines[-1][0] * 0.62 else None


def find_chorus(song):
    q = urllib.parse.urlencode({"track_name": song["title"], "artist_name": song["artist"]})
    hits = get("https://lrclib.net/api/search?" + q, tries=2) or []
    hits = [h for h in hits if h.get("syncedLyrics") and abs((h.get("duration") or 0) - song["ms"] / 1000) <= 2.5]
    return chorus(hits[0]["syncedLyrics"], song["title"]) if hits else None


def pack(r, kind, tags):
    return {"id": str(r["trackId"]), "title": r["trackName"], "artist": r["artistName"], "art": r["artworkUrl100"].replace("100x100", "300x300"),
            "preview": r["previewUrl"], "url": r["trackViewUrl"], "ms": r.get("trackTimeMillis", 0), "kind": kind, "tags": tags,
            "explicit": r.get("trackExplicitness") == "explicit"}


def main(out, old_path):
    old = {}
    if os.path.exists(old_path):
        for s in json.load(open(old_path))["songs"]:
            old[(norm(s["artist"]), norm(s["title"]))] = s
            if s.get("seed"):
                old[s["seed"]] = s
    songs, by = [], {}

    def put(s):
        k = s["id"]
        if k not in by:
            by[k] = s
            songs.append(s)
        return by[k]

    missing, wanted = [], {}
    for line in open(os.path.join(os.path.dirname(__file__), "songs_seed.txt"), encoding="utf-8"):
        if line.startswith("#") or not line.strip():
            continue
        artist, title, kind, tags = [x.strip() for x in line.split(" | ")]
        seed = f"{artist}|{title}"
        have = old.get(seed)
        if have:
            put({**{k: v for k, v in have.items() if k not in ("rank", "rankUS")}, "kind": kind, "tags": tags.split()})
            continue
        main_artist = re.split(r",| & ", artist)[0] if "Earth" not in artist and "Sons" not in artist else artist
        res = get("https://itunes.apple.com/search?" + urllib.parse.urlencode(
            {"term": f"{main_artist} {title}", "country": "de", "media": "music", "entity": "song", "limit": 15}))
        time.sleep(3.2)
        r = match((res or {}).get("results", []), artist, title)
        if not r:
            res = get("https://itunes.apple.com/search?" + urllib.parse.urlencode(
                {"term": title, "country": "de", "media": "music", "entity": "song", "attribute": "songTerm", "limit": 100}))
            time.sleep(3.2)
            r = match((res or {}).get("results", []), artist, title)
        if not r:
            missing.append(seed)
            wanted[norm(title)] = (names(artist), kind, tags.split())
            continue
        put({**pack(r, kind, tags.split()), "seed": seed})

    seeds = {(norm(s["title"])): s for s in songs}
    for land, key, top in (("de", "rank", 50), ("us", "rankUS", 50)):
        feed = get(f"https://rss.marketingtools.apple.com/api/v2/{land}/music/most-played/{top}/songs.json")
        rows = (feed or {}).get("feed", {}).get("results", [])
        print("Charts", land, len(rows))
        todo = []
        for i, row in enumerate(rows, 1):
            hit = seeds.get(norm(row["name"]))
            if hit and any(n in norm(row["artistName"]) for n in names(hit["artist"])):
                hit.setdefault(key, i)
            elif row["id"] in by:
                by[row["id"]].setdefault(key, i)
            else:
                todo.append((i, row))
        if not todo:
            continue
        look = get("https://itunes.apple.com/lookup?" + urllib.parse.urlencode({"id": ",".join(r["id"] for _, r in todo), "country": land}))
        time.sleep(3.2)
        info = {str(r.get("trackId")): r for r in (look or {}).get("results", [])}
        for i, row in todo:
            r = info.get(row["id"])
            if not r or not r.get("previewUrl") or "***" in row["name"]:
                continue
            genre = [r.get("primaryGenreName", "")] + [g["name"] for g in row.get("genres", [])]
            tags = next((GENRE[g] for g in genre if g in GENRE), "selfie freunde").split()
            if re.search(r"christmas|weihnacht|santa|feliz navidad|mistletoe|holiday|jingle|snow", norm(row["name"])):
                tags = ["weihnachten"]
            kind, w = "trend", wanted.get(norm(row["name"]))
            if w and any(n in norm(row["artistName"]) for n in w[0]):
                kind, tags = w[1], w[2]
            s = put(pack(r, kind, tags))
            s[key] = i

    for s in songs:
        if s.get("cv") == CHORUS:
            continue
        s["cv"] = CHORUS
        prev = old.get((norm(s["artist"]), norm(s["title"])))
        if prev and prev.get("cv") == CHORUS:
            s["chorus"] = prev["chorus"]
            continue
        s["chorus"] = find_chorus(s) if s["ms"] else None
        time.sleep(0.4)

    json.dump({"updated": time.strftime("%Y-%m-%d"), "songs": songs}, open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=0)
    print(len(songs), "Songs,", sum(1 for s in songs if s.get("chorus")), "mit Refrain,", sum(1 for s in songs if s.get("rank")), "in den DE-Charts")
    print("Nicht gefunden:", missing)
    if len(songs) < 100:
        sys.exit("Zu wenige Songs, Liste bleibt auf dem alten Stand")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "")
