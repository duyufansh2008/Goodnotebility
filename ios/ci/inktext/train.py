"""Train the independent temporal models and evaluate before publishing. See README.md."""
import base64
import hashlib
import io
import json
import re
import subprocess
import sys
from time import perf_counter
from pathlib import Path
from zipfile import ZipFile
import xml.etree.ElementTree as XML

import numpy as np
from scipy.io import loadmat
from sklearn.neural_network import MLPClassifier

ROOT = Path(sys.argv[1])
OUT = ROOT / "public"
OUT.mkdir(exist_ok=True)
RNG = np.random.default_rng(601)


def pinned(name, sha):
    data = (ROOT / name).read_bytes()
    if hashlib.sha256(data).hexdigest() != sha:
        raise ValueError(name)
    return data


def save(name, data):
    p = OUT / name
    p.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
    print(name, p.stat().st_size, hashlib.sha256(p.read_bytes()).hexdigest())


def resample(points, count):
    d = np.linalg.norm(np.diff(points, axis=0), axis=1).cumsum()
    d = np.r_[0, d]
    return np.stack([np.interp(np.linspace(0, d[-1], count), d, x) for x in points.T], axis=1)


def han_feature(strokes):
    points = np.asarray([resample(s, 4) for s in strokes])
    lo = points.min(axis=(0, 1))
    span = points.max(axis=(0, 1)) - lo
    unit = .7 * span + .3 * max(span.max(), 1e-6)
    return np.clip(.5 + (points - lo - .5 * span) / unit, 0, 1)


def hanzi():
    data = pinned("graphics.txt", "a28c478b5178e98f67f510b2d52fde08a69dc664654ef43498253b9b764d46ee")
    license_text = pinned("ARPHICPL.TXT", "3a5e90c0957524a89e48203febcd4492ca4393678abaa7e5b4d70f3ff32b386d")
    (OUT / "ARPHICPL.TXT").write_bytes(license_text)
    groups = {}
    for line in data.decode().splitlines():
        obj = json.loads(line)
        strokes = [np.array(stroke) * [1., -1.] for stroke in obj["medians"]]
        f = han_feature(strokes)
        # Estimate a class centroid over 12 independent perturbed copies, using
        # the same bounding-box normalization as the real-time recognizer.
        jitter = RNG.normal(0, .027, (12, len(f), 1, 2))
        shear = RNG.normal(0, .09, (12, 1, 1))
        samples = f + jitter
        samples[..., 0] += shear * (samples[..., 1] - .5)
        lo = samples.min(axis=(1, 2), keepdims=True)
        span = samples.max(axis=(1, 2), keepdims=True) - lo
        unit = .7 * span + .3 * np.maximum(span.max(axis=3, keepdims=True), 1e-6)
        centroid = (.5 + (samples - lo - .5 * span) / unit).mean(axis=0)
        weights = np.rint((f * .6 + centroid * .4) * 255).astype("uint8")
        groups.setdefault(len(strokes), {})[obj["character"]] = weights.flatten()
    buckets = []
    for length, group in sorted(groups.items()):
        encoded = np.array(list(group.values())).tobytes()
        buckets.append(dict(count=length, labels="".join(group), values=base64.b64encode(encoded).decode()))
    save("hanzi-v1.mwt", dict(
        notice="2026-12-13. Modified for Miles Write from Make Me a Hanzi graphics.txt "
               "(skishore, bddc96d41bef78427ed0e034e9f7e31d71fd1b92), derived from Arphic PL KaitiM GB and "
               "Arphic PL UKai. Projected medians to ordered stroke centroids, augmented and quantized. "
               "Copyright (C) 1999 Arphic Technology Co., Ltd. No warranty. You may copy and modify "
               "this independent data file under the complete Arphic Public License below.",
        license=license_text.decode(), version=1, buckets=buckets))
    evaluate_hanzi(groups)


def evaluate_hanzi(groups):
    def strokes(elem):
        return elem.findtext("utf8"), [np.array([[float(p.attrib["x"]), float(p.attrib["y"])]
                                                 for p in stroke]) for stroke in elem.find("strokes")]
    labels = {n: np.array(list(items)) for n, items in groups.items()}
    codes = {n: np.array(list(items.values()), dtype=np.float32) for n, items in groups.items()}
    alphabet = set.union(*(set(c) for c in groups.values()))
    for name, entries in [
        ("Tomoe", list(XML.fromstring(pinned("simplified.xml", "969862706c883c89ae6b945549b141e0051847930e04d8fa8a26aad2b3d4db11")))),
        ("Tegaki timestamps", [XML.parse(f).getroot() for f in sorted((ROOT / "timed").glob("*.xml"))])
    ]:
        total = eligible = first = top3 = 0
        start = perf_counter()
        for entry in entries:
            label, paths = strokes(entry)
            if label not in alphabet:
                continue
            total += 1
            n = len(paths)
            if n not in groups or label not in groups[n]:
                continue
            eligible += 1
            v = np.floor(han_feature(paths).reshape(-1) * 255 + .5).astype(np.float32)
            dist = ((codes[n] - v) ** 2).mean(axis=1)
            ranked = labels[n][np.argsort(dist, kind="stable")[:3]]
            first += int(ranked[0] == label)
            top3 += int(label in ranked)
        print(name, "available/in-vocabulary/count match/top1/top3", len(entries), total, eligible, first, top3,
              "wall seconds including feature extraction", round(perf_counter() - start, 3))


# Ordered pen-down paths authored for this project. Coordinates increase downwards.
SHAPES = {
    "A": "095099 2767", "B": "0009 0060816334 34869909", "C": "902003071999",
    "D": "0009 006092978909", "E": "90000999 0464", "F": "900009 0464",
    "G": "902003071989958555", "H": "0009 9099 0494", "I": "0090 5059 0999",
    "J": "0090 70782906", "K": "0009 900499", "L": "000999", "M": "0900559099",
    "N": "09009990", "O": "50200307196997937050", "P": "09006092946404",
    "Q": "50200307196997937050 6699", "R": "09006092946404 4499", "S": "9020022465977909",
    "T": "0090 5059", "U": "000729799790", "V": "005990", "W": "0029547990",
    "X": "0099 9009", "Y": "0054 905459", "Z": "00900999",
    "f": "902229 0474", "i": "5359 5050", "j": "838719 8080", "k": "0009 840699",
    "t": "404969 0393", "x": "0399 9309", "+": "0595 5059", "−": "0595",
    "=": "0292 0797", "÷": "0595 5050 5959", "×": "0099 9009", "±": "0494 5057 0999",
    "<": "900499", ">": "009409", "≤": "900397 0999", "≥": "009307 0999",
    "√": "0526596090", "∑": "9000540999", "∫": "907052472909", "π": "0292 323618 727999",
    "∞": "5420010719589492805354", "(": "9013041699", ")": "0083948609",
    "[": "90000999", "]": "00909909", "≠": "0292 0797 8019", "≈": "02126292 07176797",
    "∂": "005183975907156486", "θ": "50200307196997937050 0494", "Δ": "09509909",
}


def notation_feature(paths):
    # 24 equidistant samples of pen-down distance, with relative source time.
    p = np.concatenate(paths)
    elapsed = np.arange(len(p), dtype=float) / max(1, len(p) - 1)
    delta = np.linalg.norm(np.diff(p, axis=0), axis=1)
    delta[np.cumsum(list(map(len, paths)))[:-1] - 1] = 0
    distance = np.r_[0, delta.cumsum()]
    span = np.ptp(p, axis=0)
    xy = (p - p.min(axis=0) - span / 2) * (2 / max(1e-6, span.max()))
    t = np.linspace(0, 1, 24)
    path = np.column_stack((xy, elapsed))
    interp = np.stack([np.interp(t * distance[-1], distance, col) for col in path.T], axis=1)
    interp[:, 2] -= t
    return np.r_[interp.flatten(), min(len(paths), 5) / 3]


def digits(archive, part):
    raw = subprocess.run(["gzip", "-dc"], input=archive.read("pendigits-orig." + part + ".Z"),
                         check=True, capture_output=True).stdout.decode("ascii")
    for area in raw.split(".SEGMENT DIGIT")[1:]:
        label = area.split('"')[1]
        strokes = []
        for s in area.split(".PEN_DOWN")[1:]:
            xy = np.fromstring(s.split(".PEN_UP")[0], sep=" ").reshape(-1, 2)
            if len(xy):
                strokes.append(xy * [1, -1])
        if strokes:
            yield label, strokes


def letters(archive):
    m = loadmat(io.BytesIO(archive.read("mixoutALL_shifted.mat")), simplify_cells=True)
    meta = m["consts"]
    for label, row in zip(meta["charlabels"], m["mixout"]):
        delta = row[:2].T * meta["datanorm"][:2] * [1, -1]
        i = np.flatnonzero((delta != 0).any(axis=1))
        yield str(meta["key"][label - 1]), [delta[i[0]:i[-1]+1].cumsum(axis=0)]


def notation():
    nums = ZipFile(io.BytesIO(pinned("pendigits.zip", "1e02bea023613c2b11c9492f6f34caf975420455934f3527d270cee9a1f03b64")))
    chars = ZipFile(io.BytesIO(pinned("mw-trajectory-data.zip", "5d2db017ef0d8cf0e65ed060c9e90399f78eb9f1e3cb63e22ca8c3ef4ba67d52")))
    x, y, test = [], [], {}
    def augment(glyph, paths, copies):
        for _ in range(copies):
            transform = np.eye(2) + RNG.normal(0, .12, (2, 2))
            span = np.ptp(np.concatenate(paths), axis=0).max()
            changed = [p @ transform + RNG.normal(0, .012 * span, p.shape) for p in paths]
            feature = notation_feature(changed)
            feature[2:-1:3] *= RNG.uniform(0, 1.2)
            x.append(feature)
            y.append(glyph)
    for glyph, paths in digits(nums, "tra"):
        augment(glyph, paths, 1)
    test["digits"] = list(digits(nums, "tes"))
    test["letters"] = []
    for i, (glyph, paths) in enumerate(letters(chars)):
        if i % 5 == 0:
            test["letters"].append((glyph, paths))
        else:
            augment(glyph, paths, 4)
    for glyph, paths in SHAPES.items():
        paths = [np.array(list(map(int, stroke)), dtype=float).reshape(-1, 2) for stroke in paths.split()]
        augment(glyph, paths, 140)
    print("Training", len(x), len(set(y)))
    clf = MLPClassifier(hidden_layer_sizes=(96,), random_state=601, max_iter=80,
                        batch_size=256, learning_rate_init=.003, tol=1e-5)
    clf.fit(np.array(x), y)
    w, v = [a.T.round(6) for a in clf.coefs_]
    b, c = [a.round(6) for a in clf.intercepts_]
    labels = "".join(clf.classes_)
    save("notation-v1.mwt", dict(
        notice="Adapted 2026-12-13 for Miles Write. UCI datasets, CC BY 4.0 "
               "https://creativecommons.org/licenses/by/4.0/ . E. Alpaydin and F. Alimoglu, Pen-Based "
               "Recognition of Handwritten Digits https://doi.org/10.24432/C5MG6K ; Ben Williams, "
               "Character Trajectories https://doi.org/10.24432/C58G7V . Resampled and augmented "
               "coordinate sequences plus original synthetic templates, trained neural classifier.",
        labels=labels, version=1, hidden=w.flatten().tolist(), output=v.flatten().tolist(),
        bias=b.tolist(), offset=c.tolist()))
    for name, pairs in test.items():
        start = perf_counter()
        features = np.array([notation_feature(p) for _, p in pairs])
        logits = np.maximum(0, features @ w.T + b) @ v.T + c
        print(name, "batched seconds including feature extraction", round(perf_counter() - start, 3))
        allowed = set(label for label, _ in pairs)
        for mode in ["mixed", "restricted"]:
            if mode == "restricted":
                logits[:, [ch not in allowed for ch in labels]] = -np.inf
            ranked = clf.classes_[np.argsort(-logits, axis=1)[:, :3]]
            truth = np.array([g for g, _ in pairs])
            print(name, mode, "all/top1/top3", len(truth), (ranked[:, 0] == truth).sum(),
                  np.any(ranked == truth[:, None], axis=1).sum())
    for key in ["+", "=", "√", "A"]:
        feat = notation_feature([np.array(list(map(int, stroke)), dtype=float).reshape(-1, 2)
                                 for stroke in SHAPES[key].split()])
        logits = np.maximum(0, feat @ w.T + b) @ v.T + c
        print("Template check", key, clf.classes_[np.argsort(-logits)[:3]])


if __name__ == "__main__":
    if len(list((ROOT / "timed").glob("*.xml"))) != 53:
        raise ValueError("Run fetch.py in a clean scratch folder before evaluating")
    notation()
    hanzi()
