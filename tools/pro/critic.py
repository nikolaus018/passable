#!/usr/bin/env python3
"""Can a listener-free critic tell a DJ's transition from Passable's
transition between the same two songs?

    critic.py embed WORK_DIR ALIGNED.json [ALIGNED.json ...]   (MERT embeddings per transition)
    critic.py test  WORK_DIR                                   (cross-validated DJ-vs-Passable test)

Each transition is described relative to its own recording, so loudness,
codec and room (a phone at a bar vs a clean render) cancel out:
    for windows of 5 s: A alone (before B comes in), the handover (its
    middle), B alone (after A is gone), each embedded by MERT-v1-95M
    (layer-averaged, time-pooled, 768 numbers);
    feature = handover - (A alone + B alone) / 2, and the cosine distances
    handover<->A, handover<->B, A<->B.
A logistic regression is trained to say "DJ" or "Passable", tested by sets
held out (grouped by set, so it can't learn a set's sound). Accuracy near
50 % means that, to this critic, Passable's handovers are a DJ's. Above it,
the weights point at what still gives Passable away.
"""
import json
import os
import subprocess
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from describe import describe  # noqa: E402

SR = 24000
WIN = 5.0
_model = None


def mert():
    global _model
    if _model is None:
        import torch
        from transformers import AutoModel, Wav2Vec2FeatureExtractor
        torch.set_num_threads(4)
        m = AutoModel.from_pretrained("m-a-p/MERT-v1-95M", trust_remote_code=True).eval()
        p = Wav2Vec2FeatureExtractor.from_pretrained("m-a-p/MERT-v1-95M", trust_remote_code=True)
        # every transformer layer's output (this transformers version drops
        # output_hidden_states for MERT's own code): MERT's features are the
        # layers averaged
        layers = []
        for layer in m.encoder.layers:
            layer.register_forward_hook(lambda mod, inp, out: layers.append(out[0] if isinstance(out, tuple) else out))
        _model = (m, p, layers)
    return _model


def clip(path, start, dur):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-ss", f"{max(0, start):.3f}", "-t", f"{dur:.3f}", "-i", path,
                          "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32)


def embed(y):
    import torch
    m, p, layers = mert()
    y = y / (np.sqrt(np.mean(y ** 2)) + 1e-6) * 0.1      # level doesn't count
    layers.clear()
    with torch.no_grad():
        x = p(y, sampling_rate=SR, return_tensors="pt")
        m(x["input_values"])
    return torch.stack(layers).mean(0).mean(1).squeeze(0).numpy()


def embed_set(work, aligned_path):
    al = json.load(open(aligned_path))
    beats = np.array(al["mix_beats"])
    out = []
    for r in describe(aligned_path):
        if (r.get("fit_solo") if r.get("fit_solo") is not None else 1) > 0.5:
            continue
        b_in, a_out = beats[r["b_in_beat"]], beats[min(r["a_out_beat"] + 1, len(beats) - 1)]
        mid = 0.5 * (b_in + a_out)
        try:
            ea = embed(clip(al["mix"], b_in - WIN - 1, WIN))
            eh = embed(clip(al["mix"], mid - WIN / 2, WIN))
            eb = embed(clip(al["mix"], a_out + 1, WIN))
        except Exception as e:
            print("  skip", r["a"], "->", r["b"], e, file=sys.stderr)
            continue
        out.append({"set": r["set"], "a": r["a"], "b": r["b"], "a_index": r["a_index"], "b_index": r["b_index"],
                    "A": ea.tolist(), "H": eh.tolist(), "B": eb.tolist()})
    os.makedirs(os.path.join(work, "critic"), exist_ok=True)
    json.dump(out, open(os.path.join(work, "critic", al["name"] + ".json"), "w"))
    print(f"{al['name']}: {len(out)} transitions embedded", flush=True)


def featurize(e):
    A, H, B = (np.array(e[k]) for k in "AHB")

    def cos(x, y):
        return 1 - float(x @ y / (np.linalg.norm(x) * np.linalg.norm(y) + 1e-9))
    return np.concatenate([H - 0.5 * (A + B), [cos(H, A), cos(H, B), cos(A, B)]])


def test(work):
    from sklearn.linear_model import LogisticRegression
    from sklearn.model_selection import GroupKFold
    from sklearn.pipeline import make_pipeline
    from sklearn.preprocessing import StandardScaler
    X, y, g = [], [], []
    d = os.path.join(work, "critic")
    for f in sorted(os.listdir(d)):
        rows = json.load(open(os.path.join(d, f)))
        passable = f.startswith("passable-")
        base = f.removeprefix("passable-").removesuffix(".json")
        for e in rows:
            X.append(featurize(e))
            y.append(1 if passable else 0)
            g.append(base)
    X, y, g = np.array(X), np.array(y), np.array(g)
    print(f"{(y == 0).sum()} DJ transitions, {(y == 1).sum()} Passable transitions, {len(set(g))} sets")
    if len(set(g)) < 3 or y.min() == y.max():
        print("need DJ and Passable transitions from at least 3 sets")
        return
    accs, probs = [], np.zeros(len(y))
    for tr, te in GroupKFold(n_splits=min(5, len(set(g)))).split(X, y, g):
        clf = make_pipeline(StandardScaler(), LogisticRegression(C=0.05, max_iter=2000, class_weight="balanced"))
        clf.fit(X[tr], y[tr])
        probs[te] = clf.predict_proba(X[te])[:, 1]
        accs.append(np.mean((probs[te] > 0.5) == y[te]))
    from sklearn.metrics import roc_auc_score
    print(f"held-out accuracy {np.mean(accs) * 100:.1f} %  (50 % = can't tell), AUC {roc_auc_score(y, probs):.3f}")
    # the cosine features alone: is the handover further from its songs?
    for i, name in enumerate(["handover<->A", "handover<->B", "A<->B"]):
        col = X[:, -3 + i]
        print(f"  {name}: DJ {np.median(col[y == 0]):.3f}, Passable {np.median(col[y == 1]):.3f}")
    return probs


def main():
    if sys.argv[1] == "embed":
        for p in sys.argv[3:]:
            embed_set(sys.argv[2], p)
    else:
        test(sys.argv[2])


if __name__ == "__main__":
    main()
