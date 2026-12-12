#!/usr/bin/env python3
"""Render the kept sets with planner variants and compare each with the DJs.

    variants.py WORK_DIR NAME "--flag value ..." [NAME "flags" ...]

For each variant: Passable mixes every set in WORK_DIR/passable/passable-*/
whose stems are kept (songs.txt, all songs cached), with the variant's
passable-render flags, into WORK_DIR/variants/NAME/<set>/; each render is
aligned and described like the DJs' recordings, and compared against
WORK_DIR/rows-djs.jsonl (compare.py). GPU-safe: every render goes through
~/Library/Caches/passable-work/gpu.sh.
"""
import glob
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
PY = os.path.join(HERE, ".venv/bin/python")
GPU = os.path.expanduser("~/Library/Caches/passable-work/gpu.sh")
BIN = os.path.join(REPO, ".build/release/passable-render")


def kept_sets(work):
    out = []
    for d in sorted(glob.glob(os.path.join(work, "passable", "passable-*"))):
        songs = os.path.join(d, "songs.txt")
        if not os.path.exists(songs):
            continue
        srcs = {os.path.realpath(open(s).read().strip()) for s in glob.glob(os.path.join(work, "pcache", "*", "source.txt"))
                if os.path.exists(os.path.join(os.path.dirname(s), "vocals.L.f32"))}
        files = [l.strip() for l in open(songs) if l.strip()]
        if files and all(os.path.realpath(f) in srcs for f in files):
            out.append(d)
    return out


def main():
    work = sys.argv[1]
    pairs = list(zip(sys.argv[2::2], sys.argv[3::2]))
    sets = kept_sets(work)
    print("kept sets:", [os.path.basename(s) for s in sets], flush=True)
    for name, flags in pairs:
        rows = os.path.join(work, "variants", name, "rows.jsonl")
        aligned = []
        for d in sets:
            sid = os.path.basename(d)
            out = os.path.join(work, "variants", name, sid)
            os.makedirs(out, exist_ok=True)
            if not os.path.exists(os.path.join(out, "set.wav")):
                env = dict(os.environ, PASSABLE_CACHE=os.path.join(work, "pcache"))
                with open(os.path.join(out, "render.log"), "w") as log:
                    subprocess.run([GPU, BIN, *flags.split(), "--list", os.path.join(d, "songs.txt"), "--whole",
                                    "--out", out, "--timeline", os.path.join(out, "timeline.json")],
                                   env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
                # the songs as played, for the aligner (same as passable_side.py)
                tl = json.load(open(os.path.join(d, "tracklist.json")))
                json.dump(tl, open(os.path.join(out, "tracklist.json"), "w"))
            al_name = f"variant-{name}-{sid}"
            al = os.path.join(work, "aligned-variants", al_name + ".json")
            if not os.path.exists(al):
                # aligned into a folder of its own so study.py's report doesn't count it as Passable's
                subprocess.run([PY, os.path.join(HERE, "align.py"), work, "--audio", os.path.join(out, "set.wav"),
                                "--tracklist", os.path.join(out, "tracklist.json"), "--name", al_name],
                               check=True, stdout=subprocess.DEVNULL)
                os.makedirs(os.path.dirname(al), exist_ok=True)
                os.replace(os.path.join(work, "aligned", al_name + ".json"), al)
            aligned.append(al)
        with open(rows, "w") as f:
            subprocess.run([PY, os.path.join(HERE, "describe.py"), *aligned], stdout=f, check=True)
        print(f"\n=== {name} ({flags or 'as is'})", flush=True)
        subprocess.run([PY, os.path.join(HERE, "compare.py"), os.path.join(work, "rows-djs.jsonl"), rows])


if __name__ == "__main__":
    main()
