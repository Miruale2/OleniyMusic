#!/usr/bin/env python3
"""Tiny NumPy neural artist ranker; CPU training works locally and in Colab.

Research-only Last.fm HetRec data is opt-in. This is artist preference ranking,
not an audio generator, genre classifier or a next-track production model.
"""
import argparse
import csv
import hashlib
import io
import json
from pathlib import Path
import ssl
import time
import urllib.request
import zipfile

import numpy as np

DATA_URL = "https://files.grouplens.org/datasets/hetrec2011/hetrec2011-lastfm-2k.zip"
DATA_SHA256 = "6738f48195667ff03caaab4d32ca9a3133d8cc026b7c3cdaf6ce1010e913c59c"
LICENSE_NOTE = (
    "Last.fm HetRec 2011: non-commercial research only. Contact Last.fm for commercial use. "
    "Artist-preference experiment, not a production next-song recommender."
)


def digest(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def download_dataset(destination):
    destination = Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    if not destination.exists():
        temporary = destination.with_suffix(".partial")
        context = ssl.create_default_context()
        # Keep certificate verification; TLS1.2 works with this workspace's VPN.
        context.maximum_version = ssl.TLSVersion.TLSv1_2
        try:
            request = urllib.request.Request(DATA_URL, headers={"User-Agent": "OleniyResearch/1.0"})
            with urllib.request.urlopen(request, context=context, timeout=45) as response:
                with temporary.open("wb") as output:
                    total = 0
                    while chunk := response.read(65536):
                        total += len(chunk)
                        if total > 8 * 1024 * 1024:
                            raise ValueError("Dataset download exceeded its size limit")
                        output.write(chunk)
            if digest(temporary) != DATA_SHA256:
                raise ValueError("Dataset SHA-256 does not match the reviewed archive")
            temporary.replace(destination)
        finally:
            temporary.unlink(missing_ok=True)
    if digest(destination) != DATA_SHA256:
        raise ValueError("Dataset SHA-256 mismatch")
    return destination


def prepare_dataset(path, *, seed=42, max_artists=3000, include_tags=False):
    """Random per-user holdout, NOT temporal; vocabulary/popularity use train only."""
    rng = np.random.default_rng(seed)
    with zipfile.ZipFile(path) as archive:
        rows = csv.DictReader(io.StringIO(archive.read("user_artists.dat").decode()), delimiter="\t")
        grouped = {}
        for row in rows:
            user, artist, count = int(row["userID"]), int(row["artistID"]), int(row["weight"])
            if user > 0 and artist > 0 and count > 0:
                grouped.setdefault(user, {})[artist] = min(count, 1000000)
        # Explicit artist tagging is a second positive signal, not a play count.
        # Merge by distinct (user, artist) BEFORE holdout; never duplicate rows
        # or count epochs/negative samples as new training interactions.
        if include_tags:
            tagged = csv.DictReader(
                io.StringIO(archive.read("user_taggedartists.dat").decode()), delimiter="\t"
            )
            for row in tagged:
                user, artist = int(row["userID"]), int(row["artistID"])
                if user > 0 and artist > 0:
                    grouped.setdefault(user, {}).setdefault(artist, 1)
        artists = {
            int(row["id"]): row["name"]
            for row in csv.DictReader(
                io.StringIO(archive.read("artists.dat").decode("utf-8", errors="replace")), delimiter="\t"
            )
        }
    raw = []
    train_counts = {}
    for user in sorted(grouped):
        items = sorted(grouped[user])
        if len(items) < 10:
            continue
        rng.shuffle(items)
        val, test, train = items[0], items[1], items[2:]
        raw.append((user, train, val, test))
        for item in train:
            train_counts[item] = train_counts.get(item, 0) + 1
    vocab = sorted(sorted(train_counts, key=lambda item: (-train_counts[item], item))[:max_artists])
    index = {artist: i for i, artist in enumerate(vocab)}
    users, pairs, counts, validation, test, train_seen, all_seen = [], [], [], [], [], [], []
    for original_user, train, val, heldout in raw:
        filtered = [item for item in train if item in index]
        if val not in index or heldout not in index or len(filtered) < 5 or len(filtered) >= len(vocab) - 2:
            continue
        u = len(users)
        users.append(original_user)
        seen = {index[item] for item in filtered}
        for item in filtered:
            pairs.append((u, index[item]))
            counts.append(grouped[original_user][item])
        validation.append(index[val])
        test.append(index[heldout])
        train_seen.append(seen)
        all_seen.append(seen | {index[val], index[heldout]})
    if len(users) < 2 or len(vocab) < 10:
        raise ValueError("Not enough eligible users/artists for separate train/validation/test sets")
    pairs = np.asarray(pairs, dtype=np.int64)
    popularity = np.bincount(pairs[:, 1], minlength=len(vocab)).astype(np.float32)
    weights = np.sqrt(np.log1p(np.asarray(counts, dtype=np.float32)))
    weights = np.clip(weights / weights.mean(), 0.25, 3).astype(np.float32)
    return {
        "pairs": pairs, "weights": weights, "validation": np.asarray(validation),
        "test": np.asarray(test), "train_seen": train_seen, "all_seen": all_seen,
        "popularity": popularity, "user_ids": users, "artist_ids": vocab,
        "artist_names": [artists.get(a, str(a)) for a in vocab],
        "positive_signals": "plays+explicit-artist-tags" if include_tags else "plays",
        "raw_unique_pairs": sum(map(len, grouped.values())),
    }


class MicroRanker:
    """16-D embeddings + 8-unit nonlinear interaction layer and residual dot."""
    def __init__(self, users, artists, dimension=16, hidden=8, seed=42):
        if min(users, artists, dimension, hidden) <= 0:
            raise ValueError("Model dimensions must be positive")
        rng = np.random.default_rng(seed)
        self.params = {
            "users": rng.normal(0, 0.08, (users, dimension)).astype(np.float32),
            "artists": rng.normal(0, 0.08, (artists, dimension)).astype(np.float32),
            "W": rng.normal(0, 0.1, (dimension, hidden)).astype(np.float32),
            "b": np.zeros(hidden, np.float32),
            "q": rng.normal(0, 0.1, hidden).astype(np.float32),
            "artist_bias": np.zeros(artists, np.float32),
        }
        self.accumulators = {key: np.zeros_like(value) for key, value in self.params.items()}

    @property
    def parameter_count(self):
        return sum(value.size for value in self.params.values())

    def _forward(self, users, artists):
        p = self.params
        uv = p["users"][users] * p["artists"][artists]
        hidden = np.tanh(uv @ p["W"] + p["b"])
        scores = uv.sum(axis=-1) / np.sqrt(p["users"].shape[1]) + hidden @ p["q"] + p["artist_bias"][artists]
        return scores, uv, hidden

    def scores(self, users, artists):
        return self._forward(np.asarray(users), np.asarray(artists))[0]

    def loss_grad(self, users, positives, negatives, weights):
        p = self.params
        up, vp, vn = p["users"][users], p["artists"][positives], p["artists"][negatives]
        positive, xp, hp = self._forward(users, positives)
        negative, xn, hn = self._forward(users, negatives)
        difference = positive - negative
        loss = np.mean(np.logaddexp(0, -difference) * weights)
        g = -weights / (1 + np.exp(np.clip(difference, -30, 30))) / len(users)
        dhp = (1 - hp * hp) * p["q"] * g[:, None]
        dhn = -(1 - hn * hn) * p["q"] * g[:, None]
        base = 1 / np.sqrt(up.shape[1])
        dxp = base * g[:, None] + dhp @ p["W"].T
        dxn = -base * g[:, None] + dhn @ p["W"].T
        gradients = {key: np.zeros_like(value) for key, value in p.items()}
        np.add.at(gradients["users"], users, dxp * vp + dxn * vn)
        np.add.at(gradients["artists"], positives, dxp * up)
        np.add.at(gradients["artists"], negatives, dxn * up)
        np.add.at(gradients["artist_bias"], positives, g)
        np.add.at(gradients["artist_bias"], negatives, -g)
        gradients["W"] = xp.T @ dhp + xn.T @ dhn
        gradients["b"] = dhp.sum(axis=0) + dhn.sum(axis=0)
        gradients["q"] = ((hp - hn) * g[:, None]).sum(axis=0)
        return float(loss), gradients

    def step(self, users, positives, negatives, weights, learning_rate=0.03):
        loss, gradients = self.loss_grad(users, positives, negatives, weights)
        for key, gradient in gradients.items():
            gradient = np.clip(gradient + 1e-6 * self.params[key], -1, 1)
            self.accumulators[key] += gradient * gradient
            self.params[key] -= learning_rate * gradient / (np.sqrt(self.accumulators[key]) + 1e-7)
        return loss

    def save(self, path):
        np.savez_compressed(path, **self.params)

    @classmethod
    def load(cls, path):
        with np.load(path, allow_pickle=False) as archive:
            arrays = {key: archive[key] for key in
                      ("users", "artists", "W", "b", "q", "artist_bias")}
        model = cls(len(arrays["users"]), len(arrays["artists"]),
                    arrays["users"].shape[1], len(arrays["b"]))
        for key, value in arrays.items():
            if value.shape != model.params[key].shape or not np.isfinite(value).all():
                raise ValueError("Invalid model tensor")
            model.params[key] = value.astype(np.float32)
        return model


def evaluation_candidates(data, targets, seed=100, negative_count=99):
    rng = np.random.default_rng(seed)
    width = min(negative_count, len(data["artist_ids"]) - max(map(len, data["all_seen"])))
    if width < 1:
        raise ValueError("Not enough unseen evaluation candidates")
    candidates = []
    for u, target in enumerate(targets):
        allowed = np.asarray(sorted(set(range(len(data["artist_ids"]))) - data["all_seen"][u]))
        negatives = rng.choice(allowed, width, replace=False)
        candidates.append([int(target), *map(int, negatives)])
    return np.asarray(candidates, dtype=np.int64)


def ranking_metrics(scores, k=10):
    """Column zero is the only held-out positive; same candidates for baselines."""
    if scores.ndim != 2 or not np.isfinite(scores).all():
        raise ValueError("Expected a finite users x candidates score matrix")
    ranks = np.argsort(-scores, axis=1, kind="stable")
    # Held-out target must not win every exact tie due to column position.
    equal = (scores == scores[:, :1]).sum(axis=1)
    better = (scores > scores[:, :1]).sum(axis=1)
    rank = better + (equal + 1) / 2
    hit = rank <= k
    return {"hit_rate_at_10": float(hit.mean()),
            "ndcg_at_10": float(np.where(hit, 1 / np.log2(rank + 1), 0).mean()),
            "mrr": float((1 / rank).mean()), "users": len(ranks),
            "candidate_count": scores.shape[1]}


def evaluate(model, data, candidates):
    users = np.arange(len(candidates))[:, None]
    return ranking_metrics(model.scores(users, candidates))


def train(data, output, *, epochs=20, seed=42, dimension=16, batch_size=1024):
    output = Path(output)
    if output.exists() and any(output.iterdir()):
        raise ValueError("Output directory must be new/empty; never overwrite a prior run")
    output.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(seed)
    model = MicroRanker(len(data["user_ids"]), len(data["artist_ids"]), dimension=dimension, seed=seed)
    val_candidates = evaluation_candidates(data, data["validation"], seed=seed + 1)
    test_candidates = evaluation_candidates(data, data["test"], seed=seed + 2)
    pairs, weights = data["pairs"], data["weights"]
    best, best_epoch, stale, history = -1, 0, 0, []
    started = time.monotonic()
    for epoch in range(1, epochs + 1):
        order = rng.permutation(len(pairs))
        losses = []
        for start in range(0, len(order), batch_size):
            batch = order[start:start + batch_size]
            u, positive = pairs[batch].T
            negative = rng.integers(0, len(data["artist_ids"]), len(batch))
            for i, user in enumerate(u):
                # Training never uses validation/test labels to filter negatives.
                while int(negative[i]) in data["train_seen"][user]:
                    negative[i] = rng.integers(0, len(data["artist_ids"]))
            losses.append(model.step(u, positive, negative, weights[batch]))
        metrics = evaluate(model, data, val_candidates)
        record = {"epoch": epoch, "training_bpr_loss": float(np.mean(losses)), **metrics}
        history.append(record)
        print(json.dumps(record), flush=True)
        if metrics["ndcg_at_10"] > best + 1e-5:
            best, best_epoch, stale = metrics["ndcg_at_10"], epoch, 0
            model.save(output / "micro_artist_ranker.npz")
        else:
            stale += 1
        if stale >= 5:
            break
    model = MicroRanker.load(output / "micro_artist_ranker.npz")
    baseline_random = ranking_metrics(rng.random(test_candidates.shape))
    baseline_popular = ranking_metrics(data["popularity"][test_candidates])
    test_metrics = evaluate(model, data, test_candidates)
    results = {
        "model": "micro-neural-artist-ranker-v1", "seed": seed, "best_epoch": best_epoch,
        "parameter_count": model.parameter_count, "weights_bytes": (output / "micro_artist_ranker.npz").stat().st_size,
        "dataset_sha256": DATA_SHA256, "training_pairs": len(pairs),
        "positive_signals": data.get("positive_signals", "plays"),
        "raw_unique_pairs": data.get("raw_unique_pairs", len(pairs)),
        "split": "random leave-two-artists-out per user; NOT chronological",
        "evaluation": "one held-out artist + up to 99 fixed unseen negatives per user; NOT full catalog",
        "test": {"neural": test_metrics, "popularity": baseline_popular, "random": baseline_random},
        "beats_popularity_ndcg": test_metrics["ndcg_at_10"] > baseline_popular["ndcg_at_10"],
        "seconds": time.monotonic() - started, "history": history, "license": LICENSE_NOTE,
    }
    (output / "metrics.json").write_text(json.dumps(results, indent=2) + "\n")
    (output / "vocabulary.json").write_text(json.dumps({
        "artist_ids": data["artist_ids"], "artist_names": data["artist_names"],
        "user_ids": data["user_ids"], "license": LICENSE_NOTE,
    }, ensure_ascii=False, indent=2) + "\n")
    (output / "MODEL_CARD.md").write_text(
        "# Micro neural artist ranker (research prototype)\n\n" + LICENSE_NOTE + "\n\n"
        "16-D user/artist embeddings, 8-unit tanh interaction MLP, residual dot-product, BPR loss.\n"
        "Training uses artist play counts, NOT music/audio or per-song completion/skip events.\n"
        "Known dataset users only: no learned representation for new application users.\n"
        "Vocabulary selected using training interactions only. Validation selects checkpoint;\n"
        "test labels are evaluated once after training. Static holdout is not a next-song test.\n"
        "Do not claim an improvement unless metrics.json beats the popularity baseline.\n"
        "Production requires consented app events, new-user/content fallback, and deployment evaluation.\n"
        "No app/library credentials or private app data were uploaded or used.\n"
    )
    (output / "SHA256SUMS").write_text("".join(
        f"{digest(path)}  {path.name}\n" for path in sorted(output.iterdir()) if path.is_file()
    ))
    print(json.dumps({k: v for k, v in results.items() if k != "history"}, indent=2), flush=True)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dataset", type=Path, default=Path("data/hetrec2011-lastfm-2k.zip"))
    parser.add_argument("--output", type=Path, default=Path("artifacts/micro-v1"))
    parser.add_argument("--accept-noncommercial", action="store_true")
    parser.add_argument("--epochs", type=int, default=20)
    parser.add_argument("--max-artists", type=int, default=3000)
    parser.add_argument("--include-tags", action="store_true",
                        help="Add distinct artist-tagging positives before the holdout split")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    if not args.accept_noncommercial:
        parser.error("Read the dataset's non-commercial license; use --accept-noncommercial for research only")
    if not 1 <= args.epochs <= 100 or not 100 <= args.max_artists <= 10000:
        parser.error("Use epochs 1..100 and max-artists 100..10000")
    path = download_dataset(args.dataset)
    data = prepare_dataset(path, seed=args.seed, max_artists=args.max_artists,
                           include_tags=args.include_tags)
    train(data, args.output, epochs=args.epochs, seed=args.seed)


if __name__ == "__main__":
    main()
