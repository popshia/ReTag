#!/usr/bin/env python3
"""Fills the demo copy's data folder with albums built from the real Apple Music catalog, then builds and opens
"Sleeve Demo": a Debug build with its own bundle ID, its own settings and data, and no access to Music
(see Demo in Engine.swift). The real Sleeve keeps running untouched.

Usage: scripts/demo.py            (build and open)
       scripts/demo.py --data     (only rewrite the demo data)
"""
import hashlib, json, os, subprocess, sys, time, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.expanduser("~/Library/Application Support/Sleeve Demo")
CACHE = os.path.join(os.path.expanduser("~/Library/Caches"), "Sleeve Demo Catalog")
BUNDLE = "local.retag.demo"
os.makedirs(CACHE, exist_ok=True)


def get(endpoint, **params):
    """iTunes API call, cached on disk and paced like the app (about 20 requests a minute)."""
    q = urllib.parse.urlencode(sorted(params.items()))
    path = os.path.join(CACHE, f"{endpoint}-{hashlib.sha1(q.encode()).hexdigest()[:16]}.json")
    key = f"{endpoint}?{q}"
    cache = json.load(open(path)) if os.path.exists(path) else {}
    if key in cache:
        return cache[key]
    time.sleep(3.2)
    with urllib.request.urlopen(f"https://itunes.apple.com/{endpoint}?{q}", timeout=20) as r:
        res = json.load(r)["results"]
    json.dump({key: res}, open(path, "w"))
    return res


def album(cid, store):
    rows = get("lookup", id=cid, entity="song", country=store, limit=200)
    head = next((r for r in rows if r.get("wrapperType") == "collection"), {})
    tracks = sorted((r for r in rows if r.get("wrapperType") == "track"), key=lambda r: (r.get("discNumber", 1), r.get("trackNumber", 0)))
    return head, tracks


def find(term, store="us"):
    hit = get("search", term=term, entity="album", country=store, limit=1)
    return hit[0]["collectionId"] if hit else None


def cjk(s):
    return any(0x3040 <= ord(c) <= 0x30FF or 0x3400 <= ord(c) <= 0x9FFF for c in s or "")


def record(key_album, album_artist, display, status, tracks, *, region=None, evidence=None, cid=None, art=None,
           changes=(), written=False, cloud="subscription", prefix="X"):
    members = [{"id": f"{prefix}{i:03d}", "disc": t.get("discNumber", 1), "track": t.get("trackNumber", 0), "cloud": cloud,
                "title": t.get("trackName")}
               for i, t in enumerate(tracks)]
    r = {"key": {"album": key_album, "albumArtist": album_artist}, "displayArtist": display, "status": status,
         "changes": list(changes), "memberIDs": [m["id"] for m in members], "written": written, "members": members}
    for k, v in (("region", region), ("evidence", evidence), ("collectionId", cid), ("artwork", art)):
        if v is not None:
            r[k] = v
    return r


def change(pid, title, before, after):
    return {"persistentID": pid, "title": title, "before": before, "after": after}


def build():
    recs, review, kept, backups = [], [], [], []

    # Japanese, every song renamed: Music shows the US store's English titles
    jh, jp = album(1714599649, "jp")
    uh, us = album(1714599649, "us")
    us = us[:14]
    ch = [change(f"V{i:03d}", u["trackName"], {"name": u["trackName"]}, {"name": j["trackName"]})
          for i, (u, j) in enumerate(zip(us, jp)) if cjk(j["trackName"]) and j["trackName"] != u["trackName"]]
    replica = record(uh["collectionName"], uh["artistName"], uh["artistName"], "change", us, region="jp", evidence="scriptDiff",
                     cid=1714599649, art=uh.get("artworkUrl100"), changes=ch, prefix="V")
    recs.append(replica); review.append(replica)

    # Taiwanese, sold in one store only: weak evidence, so it asks for a look
    th, tw = album(1546580088, "tw")
    uh, us = album(1546580088, "us")
    ch = []
    for i, (u, t) in enumerate(zip(us, tw)):
        after = {"album": th["collectionName"]} if cjk(th["collectionName"]) and th["collectionName"] != uh["collectionName"] else {}
        if cjk(t["trackName"]) and t["trackName"] != u["trackName"]:
            after["name"] = t["trackName"]
        if after:
            ch.append(change(f"H{i:03d}", u["trackName"], {k: (uh["collectionName"] if k == "album" else u["trackName"]) for k in after}, after))
    hue = record(uh["collectionName"], uh["artistName"], uh["artistName"], "change", us, region="tw", evidence="singleStore",
                 cid=1546580088, art=uh.get("artworkUrl100"), changes=ch, prefix="H")
    recs.append(hue); review.append(hue)

    # English: the Taiwan store's Chinese album name goes back to the US one; already written
    uh, us = album(296016891, "us")
    th, _ = album(296016891, "tw")
    zh = "雙面碧昂絲"
    ch = [change(f"B{i:03d}", u["trackName"], {"album": zh}, {"album": uh["collectionName"]}) for i, u in enumerate(us)]
    beyonce = record(zh, uh["artistName"], uh["artistName"], "change", us, region="en", evidence="genre", cid=296016891,
                     art=uh.get("artworkUrl100"), changes=ch, written=True, prefix="B")
    recs.append(beyonce)

    # English: the same Chinese artist name on every song, shown once as the album's
    uh, us = album(1440855456, "us")
    ch = [change(f"M{i:03d}", u["trackName"], {"artist": "魔力紅樂團", "albumArtist": "魔力紅樂團"},
                 {"artist": u["artistName"], "albumArtist": uh["artistName"]}) for i, u in enumerate(us)]
    maroon = record(uh["collectionName"], "魔力紅樂團", "魔力紅樂團", "change", us, region="en", evidence="genre", cid=1440855456,
                    art=uh.get("artworkUrl100"), changes=ch, prefix="M")
    recs.append(maroon); review.append(maroon)

    # Japanese, partly matched, and its last write didn't stick
    sid = find("STRAY SHEEP Kenshi Yonezu")
    jh, jp = album(sid, "jp")
    uh, us = album(sid, "us")
    ch = [change(f"S{i:03d}", u["trackName"], {"name": u["trackName"]}, {"name": j["trackName"]})
          for i, (u, j) in enumerate(zip(us[:6], jp[:6])) if cjk(j["trackName"]) and j["trackName"] != u["trackName"]]
    stray = record(uh["collectionName"], uh["artistName"], uh["artistName"], "partial", us, region="jp", evidence="scriptDiff",
                   cid=sid, art=uh.get("artworkUrl100"), changes=ch, prefix="S")
    recs.append(stray); review.append(stray)
    failures = [{"key": stray["key"], "reason": "Music didn't keep the new names for 2 songs: they're no longer in your library."}]

    # Kept: Japanese names you chose not to take
    mid = 1446781785  # あいみょん 瞬間的シックスセンス: Japanese song names that differ from the US store's
    th, tw = album(mid, "jp")
    uh, us = album(mid, "us")
    ch = [change(f"K{i:03d}", u["trackName"], {"name": u["trackName"]}, {"name": t["trackName"]})
          for i, (u, t) in enumerate(zip(us, tw)) if cjk(t["trackName"]) and t["trackName"] != u["trackName"]]
    if cjk(th["collectionName"]):
        for c in ch:
            c["before"]["album"], c["after"]["album"] = uh["collectionName"], th["collectionName"]
    mayday = record(uh["collectionName"], uh["artistName"], uh["artistName"], "change", us, region="tw", evidence="scriptDiff",
                    cid=mid, art=uh.get("artworkUrl100"), changes=ch, prefix="K")
    mayday["region"] = "jp"
    kept.append(mayday)

    # Split: the same songs twice, as your own files under one name and Apple Music copies under another
    yid = find("周杰倫 葉惠美", "tw")
    th, tw = album(yid, "tw")
    art = th.get("artworkUrl100")
    a = record(th["collectionName"], th["artistName"], th["artistName"], "noChange", tw, region="tw", evidence="sameHan", cid=yid, art=art, prefix="Y")
    b = record(th["collectionName"] + " ", "Jay Chou", "Jay Chou", "noChange", tw[:8], region="tw", evidence="sameHan", cid=yid, art=art,
               cloud="uploaded", prefix="Z")
    recs += [a, b]
    splits = [[a, b]]

    # Split: two names that differ by one character (a straight and a curly apostrophe)
    fid = 1552791073
    uh, us = album(fid, "us")
    half = len(us) // 2
    straight = uh["collectionName"].replace("’", "'")
    curly = straight.replace("'", "’")
    f = record(straight, uh["artistName"], uh["artistName"], "noChange", us[:half], region="en", evidence="genre", cid=fid,
               art=uh.get("artworkUrl100"), prefix="F")
    g = record(curly, uh["artistName"], uh["artistName"], "noChange", us[half:], region="en", evidence="genre", cid=fid,
               art=uh.get("artworkUrl100"), prefix="G")
    recs += [f, g]
    splits.insert(0, [f, g])

    # Split inside Music: the same names, filed as two albums
    lid = find("藤井 風 LOVE ALL SERVE ALL", "jp")
    lh, lt = album(lid, "jp")
    l1 = record(lh["collectionName"], lh["artistName"], lh["artistName"], "noChange", lt[0::2], region="jp", evidence="sameHan", cid=lid,
                art=lh.get("artworkUrl100"), prefix="L")
    l2 = record(lh["collectionName"], lh["artistName"], lh["artistName"], "noChange", lt[1::2], region="jp", evidence="sameHan", cid=lid,
                art=lh.get("artworkUrl100"), prefix="M")
    splits.append([l1, l2])
    splits.sort(key=lambda g: g[0]["key"]["album"])  # as the split album check lists them: by name

    # Another language, and one Apple Music doesn't have
    oid = find("Un Verano Sin Ti Bad Bunny")
    oh, ot = album(oid, "us")
    recs.append(record(oh["collectionName"], oh["artistName"], oh["artistName"], "notJPTW", ot[:5], cid=oid, art=oh.get("artworkUrl100"), prefix="O"))
    recs.append(record("Basement Sessions", "The Night Owls", "The Night Owls", "notFound", [{"trackNumber": n} for n in range(1, 7)], prefix="N"))

    # History: the Beyoncé write, and an older write where one song didn't stick
    now = datetime.now(timezone.utc)
    iso = lambda d: d.replace(microsecond=0).isoformat().replace("+00:00", "Z")
    bc = beyonce["changes"]
    backups.append({"file": "demo-1.json", "date": iso(now - timedelta(minutes=20)), "playlists": ["Favourite Songs"],
                    "albums": [beyonce["key"]["album"]], "before": {c["persistentID"]: c["before"] for c in bc},
                    "after": {c["persistentID"]: c["after"] for c in bc}, "songAlbums": {c["persistentID"]: zh for c in bc}, "failed": {}, "auto": True})
    rc = replica["changes"][:5]
    backups.append({"file": "demo-0.json", "date": iso(now - timedelta(days=2)), "playlists": ["Favourite Songs"],
                    "albums": [replica["key"]["album"]], "before": {c["persistentID"]: c["before"] for c in rc},
                    "after": {c["persistentID"]: c["after"] for c in rc}, "songAlbums": {c["persistentID"]: replica["key"]["album"] for c in rc},
                    "failed": {rc[-1]["persistentID"]: "Music didn't answer for this song."}})
    recs.remove(replica); recs.append(replica)  # the Deck shows the last album with a cover
    return recs, review, kept, failures, backups, splits


# Artists with names in two languages, as the artist check finds them: songs per name
ARTISTS = [
    {"names": ["GorDoN", "國蛋"], "songs": {"GorDoN": 21, "國蛋": 9},
     "sources": {"GorDoN": {"stores": ["us"], "artistId": 929947296}, "國蛋": {"stores": ["tw"], "artistId": 929947296}}},
    {"names": ["周杰倫", "Jay Chou"], "songs": {"周杰倫": 11, "Jay Chou": 8},
     "sources": {"周杰倫": {"stores": ["tw"], "artistId": 300117743}, "Jay Chou": {"stores": ["us"], "artistId": 300117743}}},
    {"names": ["VAUNDY", "Vaundy"], "songs": {"VAUNDY": 10, "Vaundy": 14},
     "sources": {"Vaundy": {"stores": ["jp", "us"], "artistId": 1487570516}}},
    {"names": ["Jerry Li", "李權哲"], "songs": {"Jerry Li": 9, "李權哲": 0}},
]


def write_data():
    recs, review, kept, failures, backups, splits = build()
    os.makedirs(os.path.join(DATA, "History"), exist_ok=True)
    for f in os.listdir(os.path.join(DATA, "History")):
        os.remove(os.path.join(DATA, "History", f))
    for name, value in (("results.json", recs), ("review.json", review), ("kept.json", kept), ("failures.json", failures), ("seen.json", []),
                        ("splits.json", splits), ("artistGroups.json", ARTISTS), ("artists.json", [{"keep": "Jerry Li", "others": ["李權哲"]}]),
                        ("missed.json", [{"record": r, "checked": (datetime.now(timezone.utc) - timedelta(days=2)).replace(microsecond=0).isoformat().replace("+00:00", "Z")}
                                         for r in recs if r["status"] == "notFound"])):
        json.dump(value, open(os.path.join(DATA, name), "w"), ensure_ascii=False)
    for b in backups:
        json.dump(b, open(os.path.join(DATA, "History", b["file"]), "w"), ensure_ascii=False)
    d = lambda *a: subprocess.run(["defaults", "write", BUNDLE, *a], check=True)
    d("onboarded", "-bool", "YES"); d("watchLibrary", "-bool", "NO"); d("scheduleOn", "-bool", "NO")
    d("checkUpdates", "-bool", "NO"); d("notifyBackground", "-bool", "NO"); d("recheckAll", "-bool", "NO")
    d("lastRun", "-date", datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S +0000"))
    d("artistsChecked", "-date", (datetime.now(timezone.utc) - timedelta(minutes=8)).strftime("%Y-%m-%d %H:%M:%S +0000"))
    d("splitsChecked", "-date", (datetime.now(timezone.utc) - timedelta(minutes=5)).strftime("%Y-%m-%d %H:%M:%S +0000"))
    d("lastCounts", "-array", "-integer", str(len(recs)), "-integer", str(len(review)), "-integer", str(len(beyonce_songs(recs))))
    print(f"{len(recs)} albums, {len(review)} pending review, {len(kept)} kept, {len(backups)} writes in History -> {DATA}")


def beyonce_songs(recs):
    return [c for r in recs if r.get("written") for c in r["changes"]]


def build_and_open():
    out = os.path.join(ROOT, "build", "demo")
    subprocess.run(["xcodebuild", "-project", "Sleeve.xcodeproj", "-scheme", "Sleeve", "-configuration", "Debug",
                    "-derivedDataPath", out, "-quiet", "build", f"PRODUCT_BUNDLE_IDENTIFIER={BUNDLE}"], cwd=ROOT)
    built = os.path.join(out, "Build", "Products", "Debug", "Sleeve.app")
    app = os.path.join(out, "Sleeve Demo.app")
    subprocess.run(["rm", "-rf", app], check=True)
    subprocess.run(["cp", "-R", built, app], check=True)
    plist = os.path.join(app, "Contents", "Info.plist")
    for k in ("CFBundleName", "CFBundleDisplayName"):
        subprocess.run(["plutil", "-replace", k, "-string", "Sleeve Demo", plist], check=True)
    subprocess.run(["codesign", "--force", "--deep", "-s", "-", app], check=True, capture_output=True)
    subprocess.run(["pkill", "-f", "Sleeve Demo.app/Contents/MacOS"])  # never the real Sleeve
    time.sleep(1)
    subprocess.run(["open", "-n", app, "--args", "-SleeveDemo", *sys.argv[1:]], check=True)
    print(f"Opened {app}")


if __name__ == "__main__":
    write_data()
    if "--data" not in sys.argv:
        build_and_open()
