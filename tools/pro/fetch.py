#!/usr/bin/env python3
"""Fetch the audio of harvested DJ sets and of the songs they play.

    fetch.py WORK_DIR [--max-sets N] [--per-channel K]

Reads WORK_DIR/mixes.json (harvest.py). For up to N sets (at most K from
one channel, so no single DJ's habits dominate) it downloads the set's
audio and looks every tracklist entry up on YouTube Music (songs filter,
the same search Passable uses), downloading the first hit of a plausible
length. Audio is YouTube's Opus stream, kept as is (never re-encoded).

Writes WORK_DIR/sets/<id>.json: the set's tracklist with each entry's
resolved song (video id, title, artist, length) or null.
"""
import argparse
import json
import os
import re
import subprocess
import urllib.request

SEARCH = "https://music.youtube.com/youtubei/v1/search?prettyPrint=false"
SONGS = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"


def song_search(query):
    body = json.dumps({"context": {"client": {"clientName": "WEB_REMIX", "clientVersion": "1.20250101.01.00",
                                              "hl": "en"}}, "query": query, "params": SONGS}).encode()
    req = urllib.request.Request(SEARCH, body, {"Content-Type": "application/json",
                                                "Origin": "https://music.youtube.com"})
    data = json.load(urllib.request.urlopen(req, timeout=20))
    rows = []

    def walk(n):
        if isinstance(n, dict):
            if "musicResponsiveListItemRenderer" in n:
                rows.append(n["musicResponsiveListItemRenderer"])
                return
            for v in n.values():
                walk(v)
        elif isinstance(n, list):
            for v in n:
                walk(v)
    walk(data)
    out = []
    for r in rows:
        vid = (r.get("playlistItemData") or {}).get("videoId")
        cols = r.get("flexColumns") or []
        if not vid or len(cols) < 2:
            continue
        text = ["".join(x.get("text", "") for x in
                        ((c.get("musicResponsiveListItemFlexColumnRenderer") or {}).get("text") or {}).get("runs", []))
                for c in cols]
        parts = text[1].split(" • ")
        dur = None
        if parts and re.fullmatch(r"\d+:\d{2}(:\d{2})?", parts[-1]):
            dur = 0
            for p in parts.pop().split(":"):
                dur = dur * 60 + int(p)
        out.append({"id": vid, "title": text[0], "artist": parts[0] if parts else "", "duration": dur})
    return out


def clean(title):
    t = re.sub(r"<untitled chapter \d+>", "", title, flags=re.I)
    t = re.sub(r"\[[^\]]*\]|\((?:clean|dirty|intro|edit|extended|quick hit|transition)[^)]*\)", " ", t, flags=re.I)
    t = re.sub(r"^\s*\d+[.)]\s*", "", t)
    return re.sub(r"\s+", " ", t).strip(" -–—|")


def download(vid, path):
    if os.path.exists(path):
        return True
    tmp = path + ".part-dir"
    os.makedirs(tmp, exist_ok=True)
    for fmt in ["251/bestaudio[acodec=opus]", "140/bestaudio[ext=m4a]"]:
        r = subprocess.run(["yt-dlp", "--no-playlist", "--no-progress", "-q", "-f", fmt, "-o",
                            os.path.join(tmp, "a.%(ext)s"), f"https://www.youtube.com/watch?v={vid}"],
                           capture_output=True, text=True)
        files = os.listdir(tmp)
        if r.returncode == 0 and files:
            ext = os.path.splitext(files[0])[1]
            os.rename(os.path.join(tmp, files[0]), os.path.splitext(path)[0] + ext)
            os.rmdir(tmp)
            return True
    for f in os.listdir(tmp):
        os.remove(os.path.join(tmp, f))
    os.rmdir(tmp)
    return False


def audio_path(folder, vid):
    for ext in (".webm", ".opus", ".m4a"):
        p = os.path.join(folder, vid + ext)
        if os.path.exists(p):
            return p
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("work")
    ap.add_argument("--max-sets", type=int, default=40)
    ap.add_argument("--per-channel", type=int, default=3)
    a = ap.parse_args()
    mixes = json.load(open(os.path.join(a.work, "mixes.json")))
    for d in ("sets", "audio/mixes", "audio/tracks"):
        os.makedirs(os.path.join(a.work, d), exist_ok=True)
    per = {}
    chosen = []
    # most tracks first: denser tracklists are more likely real club sets
    for m in sorted(mixes.values(), key=lambda m: -len(m["tracks"])):
        ch = m.get("channel") or "?"
        if per.get(ch, 0) >= a.per_channel:
            continue
        per[ch] = per.get(ch, 0) + 1
        chosen.append(m)
        if len(chosen) >= a.max_sets:
            break
    for i, m in enumerate(chosen):
        out = os.path.join(a.work, "sets", m["id"] + ".json")
        if os.path.exists(out):
            continue
        mixdir = os.path.join(a.work, "audio/mixes")
        if not audio_path(mixdir, m["id"]) and not download(m["id"], os.path.join(mixdir, m["id"] + ".webm")):
            print("set download failed", m["id"], flush=True)
            continue
        rows = []
        for t in m["tracks"]:
            q = clean(t["title"])
            hit = None
            if q:
                try:
                    hits = [h for h in song_search(q) if h["duration"] and 90 <= h["duration"] <= 480]
                except Exception as e:  # network hiccup: leave the entry unresolved
                    hits = []
                if hits:
                    hit = hits[0]
                    tdir = os.path.join(a.work, "audio/tracks")
                    if not audio_path(tdir, hit["id"]) and not download(hit["id"], os.path.join(tdir, hit["id"] + ".webm")):
                        hit = None
            rows.append({"start": t["start"], "title": t["title"], "query": q, "song": hit})
        json.dump({**m, "tracks": rows}, open(out, "w"), indent=1)
        print(f"{i + 1}/{len(chosen)} {m['id']} {sum(r['song'] is not None for r in rows)}/{len(rows)} songs  "
              f"{m['title'][:60]}", flush=True)


if __name__ == "__main__":
    main()
