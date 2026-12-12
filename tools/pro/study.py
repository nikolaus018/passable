#!/usr/bin/env python3
"""Drive the DJ-vs-Passable study end to end.

    study.py djs WORK_DIR                  align every fetched set (repeats until
                                            fetch.py is done and all are aligned)
    study.py passable WORK_DIR [--sets N] [--songs M] [--keep K]
                                            Passable mixes the first M songs of N sets
                                            in the DJ's order (stems kept for K sets),
                                            then its render is aligned the same way
    study.py report WORK_DIR                descriptors of both sides and the comparison

Logs to WORK_DIR/study.log.
"""
import argparse
import glob
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PY = os.path.join(HERE, ".venv/bin/python")


def log(work, msg):
    line = time.strftime("%F %T ") + msg
    print(line, flush=True)
    open(os.path.join(work, "study.log"), "a").write(line + "\n")


def fetch_running():
    return subprocess.run(["pgrep", "-f", "fetch.py"], capture_output=True).returncode == 0


def djs(work):
    while True:
        todo = [os.path.basename(p)[:-5] for p in sorted(glob.glob(os.path.join(work, "sets", "*.json"))
                                                         , key=os.path.getmtime)
                if not os.path.exists(os.path.join(work, "aligned", os.path.basename(p)))
                and not os.path.exists(os.path.join(work, "aligned", os.path.basename(p)[:-5] + ".claimed"))]
        if not todo:
            if not fetch_running():
                log(work, "djs: all sets aligned")
                return
            time.sleep(60)
            continue
        sid = todo[0]
        # claim it, so a second worker takes the next one
        os.makedirs(os.path.join(work, "aligned"), exist_ok=True)
        claim = os.path.join(work, "aligned", sid + ".claimed")
        try:
            os.close(os.open(claim, os.O_CREAT | os.O_EXCL))
        except FileExistsError:
            continue
        t0 = time.time()
        r = subprocess.run([PY, os.path.join(HERE, "align.py"), work, sid], capture_output=True, text=True)
        log(work, f"djs: {sid} {r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr.strip()[-300:]} "
                  f"({time.time() - t0:.0f} s)")
        os.remove(claim)
        if r.returncode != 0:     # don't retry a set that fails forever
            os.makedirs(os.path.join(work, "aligned"), exist_ok=True)
            json.dump({"failed": r.stderr[-2000:]}, open(os.path.join(work, "aligned", sid + ".json"), "w"))


def passable(work, n_sets, n_songs, keep):
    done = 0
    tried = set()
    while done < n_sets:
        sets = sorted(glob.glob(os.path.join(work, "sets", "*.json")), key=os.path.getmtime)
        cand = [p for p in sets if p not in tried and
                sum(1 for t in json.load(open(p))["tracks"] if t.get("song")) >= n_songs]
        if not cand:
            if not fetch_running():
                break
            time.sleep(60)
            continue
        p = cand[0]
        tried.add(p)
        sid = os.path.basename(p)[:-5]
        name = f"passable-{sid}"
        out = os.path.join(work, "passable", name)
        if not os.path.exists(os.path.join(out, "set.wav")):
            t0 = time.time()
            args = [sys.executable, os.path.join(HERE, "passable_side.py"), work, sid, "--first", str(n_songs),
                    "--name", name] + (["--keep-stems"] if done < keep else [])
            r = subprocess.run(args, capture_output=True, text=True)
            log(work, f"passable: {sid} rendered: {(r.stdout or r.stderr).strip()[-200:]} ({time.time() - t0:.0f} s)")
            if r.returncode != 0:
                continue
        if not os.path.exists(os.path.join(work, "aligned", name + ".json")):
            r = subprocess.run([PY, os.path.join(HERE, "align.py"), work, "--audio", os.path.join(out, "set.wav"),
                                "--tracklist", os.path.join(out, "tracklist.json"), "--name", name],
                               capture_output=True, text=True)
            log(work, f"passable: {name} aligned: {(r.stdout or r.stderr).strip()[-200:]}")
        done += 1
    log(work, f"passable: {done} sets done")


def report(work):
    al = sorted(glob.glob(os.path.join(work, "aligned", "*.json")))
    pro = [p for p in al if not os.path.basename(p).startswith("passable-") and "failed" not in open(p).read(200)]
    pas = [p for p in al if os.path.basename(p).startswith("passable-")]
    for name, files in (("djs", pro), ("passable", pas)):
        with open(os.path.join(work, f"rows-{name}.jsonl"), "w") as f:
            subprocess.run([PY, os.path.join(HERE, "describe.py"), *files], stdout=f, check=True)
    subprocess.run([PY, os.path.join(HERE, "compare.py"), os.path.join(work, "rows-djs.jsonl"),
                    os.path.join(work, "rows-passable.jsonl")])
    # the listener-free critic: MERT embeddings of every usable transition,
    # then a held-out DJ-vs-Passable test
    todo = [p for p in pro + pas
            if not os.path.exists(os.path.join(work, "critic", os.path.basename(p)))]
    if todo:
        subprocess.run(["nice", "-n", "10", PY, os.path.join(HERE, "critic.py"), "embed", work, *todo],
                       stderr=subprocess.DEVNULL)
    subprocess.run([PY, os.path.join(HERE, "critic.py"), "test", work])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["djs", "passable", "report"])
    ap.add_argument("work")
    ap.add_argument("--sets", type=int, default=10)
    ap.add_argument("--songs", type=int, default=20)
    ap.add_argument("--keep", type=int, default=3)
    a = ap.parse_args()
    if a.what == "djs":
        djs(a.work)
    elif a.what == "passable":
        passable(a.work, a.sets, a.songs, a.keep)
    else:
        report(a.work)


if __name__ == "__main__":
    main()
