"""Train the preview-only trajectory residual. See README.md for data provenance."""
import hashlib
import io
import sys
from pathlib import Path
from zipfile import ZipFile

import numpy as np
from scipy.io import loadmat

DIGEST = "5d2db017ef0d8cf0e65ed060c9e90399f78eb9f1e3cb63e22ca8c3ef4ba67d52"
HELD_OUT = "dmrv"
RNG = np.random.default_rng(175)
PROFILES = [(200, 120), (240, 120), (120, 120), (120, 60), (60, 60)]


def load(path):
    data = Path(path).read_bytes()
    if hashlib.sha256(data).hexdigest() != DIGEST:
        raise ValueError("Expected the pinned UCI Character Trajectories archive")
    with ZipFile(io.BytesIO(data)) as files:
        mat = loadmat(io.BytesIO(files.read("mixoutALL_shifted.mat")), simplify_cells=True)
    meta = mat["consts"]
    assert meta["dt"] == .005 and len(mat["mixout"]) == 2858
    labels = meta["key"][meta["charlabels"] - 1]
    hold = np.isin(labels, list(HELD_OUT))
    # Undo channel-specific normalization. 40 restored Wacom units per display
    # point defines an illustrative physical scale for the two display cutoffs.
    velocity = [row[:2].T * meta["datanorm"][:2] / 40 for row in mat["mixout"]]
    # Padding zeros are alignment artifacts, not extra stationary samples.
    paths = []
    for v in velocity:
        moving = np.flatnonzero((v != 0).any(axis=1))
        paths.append(v[moving[0]:moving[-1]+1].cumsum(axis=0))
    return paths, hold


def dataset(paths, profiles, noise):
    data = []
    for i, path in enumerate(paths):
        hz, display = profiles[i % len(profiles)]
        horizon = 1 / display
        # Pick endpoints on the source time grid. Select history using only
        # earlier points. Future positions are used only for the target.
        end = np.arange(0, len(path) - 1 - horizon * 200)
        dt = RNG.uniform(.93, 1.07, size=(len(end), 4)) / hz
        when = end[:, None] + np.column_stack((np.zeros(len(end)), -dt.cumsum(axis=1), np.full(len(end), horizon))) * 200
        valid = when[:, 4] >= 0
        when, dt = when[valid], dt[valid]
        ix = when.astype(int)
        p = path[ix] + (path[ix+1] - path[ix]) * (when - ix)[:, :, None]
        if noise is None:
            # Vary the noise floor per history, without perturbing the target.
            level = RNG.choice([.01, .05, .10, .20], size=(len(dt), 1, 1), p=[.25, .30, .30, .15])
            p[:, :5] += RNG.normal(size=p[:, :5].shape) * level
        elif noise:
            p[:, :5] += RNG.normal(0, noise, size=p[:, :5].shape)
        data.append(np.column_stack((p.reshape(len(dt), 12), dt, np.full(len(dt), horizon))))
    raw = np.concatenate(data)
    p, dt, horizon = raw[:, :12].reshape(-1, 6, 2), raw[:, 12:16], raw[:, 16]
    velocity = -np.diff(p[:, :5], axis=1) / dt[:, :, None]
    speed = np.maximum(np.linalg.norm(velocity, axis=2), 1e-9)
    axis = velocity[:, 0] / speed[:, 0, None]
    basis = np.stack((axis, axis[:, ::-1] * [-1, 1]), axis=2)
    ratio = speed[:, 1:] / speed[:, :1]
    local = (velocity[:, 1:] @ basis) / speed[:, :1, None]
    cos = local[:, :, 0] / ratio
    keep = ((speed[:, 0] >= 20) & (speed[:, 0] * dt[:, 0] >= .1)
            & (ratio[:, 0] >= .6) & (ratio[:, 0] <= 1.7) & (cos[:, 0] >= .80)
            & ((ratio >= .33) & (ratio <= 3) & (cos >= .45)).all(axis=1))
    mid = dt.cumsum(axis=1) - .5 * dt
    gain = (.5 * (horizon + dt[:, 0]))[:, None] / (mid[:, 1:] - mid[:, :1])
    features = (([1, 0] - local) * gain[:, :, None]).reshape(-1, 6)
    distance = speed[:, 0] * horizon
    target = ((p[:, 5] - p[:, 0])[:, None, :] @ basis)[:, 0]
    return features[keep], target[keep], distance[keep], len(features)


def train(x, target, distance):
    # A 6 → 12 → 2 bias-free tanh network. Zero acceleration gives exactly
    # zero correction. Optimize dimensionless residuals with robust Huber loss.
    y = target / distance[:, None] - [1, 0]
    w = RNG.normal(0, .5, (6, 12))
    v = RNG.normal(0, .1, (12, 2))
    adam = [[np.zeros_like(z), np.zeros_like(z)] for z in [w, v]]
    for step in range(1, 4501):
        ix = RNG.integers(0, len(x), size=512)
        batch, truth = x[ix].copy(), y[ix].copy()
        batch[::2, 1::2] *= -1
        truth[::2, 1] *= -1
        hidden = np.tanh(batch @ w)
        grad = np.clip(hidden @ v - truth, -.12, .12) / len(ix)
        grads = [batch.T @ ((grad @ v.T) * (1 - hidden**2)), hidden.T @ grad]
        for weight, (m, s), g in zip([w, v], adam, grads):
            m[:] = .9 * m + .1 * g
            s[:] = .999 * s + .001 * g**2
            rate = .006 * (1 - step / 5000)
            weight -= rate * m / (1 - .9**step) / (np.sqrt(s / (1 - .999**step)) + 1e-8)
    return w, v


def evaluate(weights, x, truth, distance, count):
    w, v = weights
    delta = np.tanh(x @ w) @ v
    direction = np.clip(delta, [-.4, -.32], [.12, .32]) + [1, 0]
    length = np.linalg.norm(direction, axis=1)
    limit = np.minimum(distance, 12)
    predicted = direction * np.minimum(distance, limit / length)[:, None]
    baseline = limit[:, None] * [1, 0]
    err = np.linalg.norm(np.stack([baseline, predicted]) - truth, axis=2)
    print(f"{len(x)}/{count} ({len(x) / count:.1%})",
          "mean", err.mean(axis=1).round(4), "p95", np.quantile(err, .95, axis=1).round(4),
          f"reduction {1 - err[1].mean() / err[0].mean():.1%}")


def export(weights):
    src = Path(__file__).resolve().parents[2] / "MilesWrite/TrajectoryModel.swift"
    marker = "    // Generated weights"
    prefix, _ = src.read_text().split(marker)
    code = prefix + marker + " from ios/ci/trajectory/train.py.\n"
    for key, matrix in zip(["hiddenWeights", "outputWeights"], weights):
        code += "    private static let " + key + ": [Double] = [\n"
        for row in matrix.T.reshape(-1, 6):
            code += "        " + ", ".join(format(value, ".17g") for value in row) + ",\n"
        code += "    ]\n"
    src.write_text(code + "}\n")


if __name__ == "__main__":
    paths, hold = load(sys.argv[1])
    train_paths = [paths[i] for i in RNG.permutation(np.flatnonzero(~hold))]
    test_paths = [paths[i] for i in np.flatnonzero(hold)]
    print("Train/test strokes:", len(train_paths), len(test_paths))
    features, target, dist, _ = dataset(train_paths, PROFILES, None)
    print("Training windows:", len(features))
    weights = train(features, target, dist)
    for profile in PROFILES:
        print(profile, end=" ")
        evaluate(weights, *dataset(test_paths, [profile], 0))
    for noise in [.03, .05, .10, .20]:
        print(f"240/120 + {noise} pt noise", end=" ")
        evaluate(weights, *dataset(test_paths, [(240, 120)], noise))
    export(weights)
