#!/usr/bin/env python3
"""Have Passable mix a DJ set's own songs in the DJ's order, for a
like-for-like comparison: same songs, same order, Passable's transitions.

    passable_side.py WORK_DIR SET_ID [--bin PATH] [--keep-stems]

Songs are separated into WORK_DIR/pcache (PASSABLE_CACHE, never the app's
own cache), one GPU job at a time through ~/Library/Caches/passable-work/gpu.sh.
Writes WORK_DIR/passable/<id>/set.wav, timeline.json (passable-render
--timeline) and tracklist.json (align.py --tracklist: the songs as played,
with the files their features come from). Unless --keep-stems, the set's
stems are deleted afterwards (the disk can't hold many sets' stems), its
analysis kept.
"""
import argparse
import json
import os
import shutil
import subprocess

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GPU = os.path.expanduser("~/Library/Caches/passable-work/gpu.sh")


def audio_path(folder, vid):
    for ext in (".webm", ".opus", ".m4a"):
        p = os.path.join(folder, vid + ext)
        if os.path.exists(p):
            return p
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("work")
    ap.add_argument("set_id")
    ap.add_argument("--bin", default=os.path.join(REPO, ".build/release/passable-render"))
    ap.add_argument("--keep-stems", action="store_true")
    ap.add_argument("--first", type=int, help="only the set's first N songs (a quick check)")
    ap.add_argument("--name", help="output folder name (default: the set id)")
    a = ap.parse_args()
    st = json.load(open(os.path.join(a.work, "sets", a.set_id + ".json")))
    tdir = os.path.join(a.work, "audio/tracks")
    pin = os.path.join(a.work, "passable-in")
    out = os.path.join(a.work, "passable", a.name or a.set_id)
    os.makedirs(pin, exist_ok=True)
    os.makedirs(out, exist_ok=True)
    played, files = [], []
    last = None
    for k, t in enumerate(st["tracks"]):
        s = t.get("song")
        if not s or s["id"] == last:
            continue
        src = audio_path(tdir, s["id"])
        if not src:
            continue
        # Passable reads Ogg Opus / M4A; YouTube's WebM is remuxed, not re-encoded
        dst = os.path.join(pin, s["id"] + (".m4a" if src.endswith(".m4a") else ".opus"))
        if not os.path.exists(dst):
            if src.endswith(".m4a"):
                shutil.copyfile(src, dst)
            else:
                subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", src, "-c:a", "copy", "-vn", dst], check=True)
        if dst in files:      # a song played twice: Passable plays each once
            continue
        if a.first and len(files) >= a.first:
            break
        last = s["id"]
        files.append(dst)
        played.append({"start": None, "title": t["title"], "song": s, "path": src, "set_index": k})
    lst = os.path.join(out, "songs.txt")
    open(lst, "w").write("\n".join(files) + "\n")
    env = dict(os.environ, PASSABLE_CACHE=os.path.join(a.work, "pcache"))
    cmd = [GPU, a.bin, "--list", lst, "--whole", "--out", out, "--timeline", os.path.join(out, "timeline.json")]
    with open(os.path.join(out, "render.log"), "w") as log:
        subprocess.run(cmd, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    tl = json.load(open(os.path.join(out, "timeline.json")))
    for p, s in zip(played, tl["songs"]):
        # where the song's first second lands in the set: the chapter start
        p["start"] = s["song_to_master"][0][1]
    json.dump({"id": a.set_id, "tracks": played}, open(os.path.join(out, "tracklist.json"), "w"), indent=1)
    if not a.keep_stems:
        # whole song folders (half a folder would leave markers saying its
        # stems are there); a later run separates them again
        mine = set(os.path.realpath(f) for f in files)
        for song in os.listdir(env["PASSABLE_CACHE"]):
            d = os.path.join(env["PASSABLE_CACHE"], song)
            src = os.path.join(d, "source.txt")
            if os.path.isfile(src) and os.path.realpath(open(src).read().strip()) in mine:
                shutil.rmtree(d)
    print(f"{a.set_id}: Passable mixed {len(files)} songs")


if __name__ == "__main__":
    main()
