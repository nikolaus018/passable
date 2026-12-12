#!/usr/bin/env python3
"""Find real DJ sets in Passable's genres whose tracklists carry timestamps.

    harvest.py OUT_DIR

Searches YouTube (through yt-dlp) for open-format, hip-hop, R&B, pop and
club-pop DJ sets, reads each candidate's chapters (or timestamped lines in
its description) and keeps sets that:
  - run 25-180 minutes,
  - list at least 10 tracks with timestamps, most of them "Artist - Title",
  - are not tutorials, nonstop compilations or "playlist" uploads.
Writes OUT_DIR/mixes.json: one entry per set with its tracklist (start
seconds, raw title). Re-running adds new finds and keeps old ones.
"""
import json
import os
import re
import subprocess
import sys

QUERIES = [
    "open format dj set live", "open format dj mix", "open format club set",
    "hip hop party mix live dj set", "hip hop r&b club mix dj set",
    "throwback hip hop mix dj set", "2000s hip hop r&b dj mix",
    "2010s club hits dj mix", "2010s party mix dj set", "club pop dj set",
    "top 40 dj mix live", "pop hits dj set live", "dance pop dj mix 2010s",
    "edm pop club mix dj set", "deutschrap mix dj set", "deutschrap party mix",
    "dancehall party mix dj set", "afrobeats hip hop dj set", "reggaeton hip hop open format mix",
    "wedding dj set open format", "bar dj set hip hop pop", "mashup dj set live club",
    "emo rap mix", "rap party mix dj", "latin pop hip hop dj set", "uk rap drill dj set",
    "old school party mix dj", "nightclub live dj set hip hop pop",
]
REJECT = re.compile(r"tutorial|how to|tips|lesson|nonstop|non-stop|playlist|lyrics|karaoke|"
                    r"compilation|best songs|1 hour of|sleep|study|lofi|lo-fi", re.I)
TS = re.compile(r"(?m)^\s*\[?\(?(\d{1,2}:\d{2}(?::\d{2})?)\)?\]?\s*[-–—:|.]?\s*(.+?)\s*$")


def seconds(t):
    s = 0
    for p in t.split(":"):
        s = s * 60 + int(p)
    return s


def tracklist(info):
    ch = info.get("chapters") or []
    if len(ch) >= 10:
        return [(c["start_time"], c["title"]) for c in ch]
    rows = [(seconds(t), x) for t, x in TS.findall(info.get("description") or "")]
    rows = sorted(set(rows))
    return rows


def good(rows, duration):
    if len(rows) < 10:
        return False
    named = sum(1 for _, t in rows if re.search(r"\s[-–—x]\s|\bft\.?\b|\bfeat", t, re.I))
    if named < 0.6 * len(rows):
        return False
    gaps = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
    # an open-format set changes songs every 1-4 minutes
    med = sorted(gaps)[len(gaps) // 2]
    return 40 <= med <= 300 and rows[-1][0] < duration


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, "mixes.json")
    mixes = json.load(open(path)) if os.path.exists(path) else {}
    seen = set(mixes) | set(json.load(open(path + ".rejected")) if os.path.exists(path + ".rejected") else [])
    rejected = set(seen) - set(mixes)
    for q in QUERIES:
        res = subprocess.run(["yt-dlp", "--flat-playlist", "-j", f"ytsearch40:{q}"],
                             capture_output=True, text=True)
        for line in res.stdout.splitlines():
            e = json.loads(line)
            vid, dur, title = e["id"], e.get("duration") or 0, e.get("title") or ""
            if vid in seen:
                continue
            seen.add(vid)
            if not (25 * 60 <= dur <= 180 * 60) or REJECT.search(title):
                rejected.add(vid)
                continue
            r = subprocess.run(["yt-dlp", "-j", "--skip-download", f"https://www.youtube.com/watch?v={vid}"],
                               capture_output=True, text=True)
            if r.returncode != 0:
                rejected.add(vid)
                continue
            info = json.loads(r.stdout)
            rows = tracklist(info)
            if not good(rows, dur):
                rejected.add(vid)
                continue
            mixes[vid] = {"id": vid, "title": title, "channel": e.get("channel"), "duration": dur,
                          "query": q, "tracks": [{"start": s, "title": t} for s, t in rows]}
            print(f"{len(mixes):4d} {vid} {len(rows):3d} tracks {dur // 60:4d} min  {title[:70]}", flush=True)
            json.dump(mixes, open(path, "w"), indent=1)
        json.dump(sorted(rejected), open(path + ".rejected", "w"))
    print(f"{len(mixes)} sets, {sum(len(m['tracks']) for m in mixes.values())} tracks")


if __name__ == "__main__":
    main()
