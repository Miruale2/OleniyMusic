#!/usr/bin/env python3
"""Export the artist tower/MLP, NOT dataset user embeddings, for Go inference."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np


def export(source, destination):
    source, destination = Path(source), Path(destination)
    vocabulary = json.loads((source / "vocabulary.json").read_text())
    metrics = json.loads((source / "metrics.json").read_text())
    with np.load(source / "micro_artist_ranker.npz", allow_pickle=False) as model:
        p = {key: model[key] for key in ("artists", "W", "b", "q", "artist_bias")}
    if any(not np.isfinite(value).all() for value in p.values()):
        raise ValueError("Nonfinite model weights")
    document = {
        "format": "oleniy-artist-ranker-v1",
        "license": "noncommercial-research",
        "training_pairs": metrics["training_pairs"],
        "dataset_sha256": metrics["dataset_sha256"],
        "artist_names": vocabulary["artist_names"],
        **{key: value.tolist() for key, value in p.items()},
    }
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open("x") as f:
        json.dump(document, f, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        f.write("\n")
    checksum = hashlib.sha256(destination.read_bytes()).hexdigest()
    with destination.with_suffix(".json.sha256").open("x") as f:
        f.write(f"{checksum}  {destination.name}\n")
    print(json.dumps({"path": str(destination), "sha256": checksum,
                      "bytes": destination.stat().st_size,
                      "training_pairs": metrics["training_pairs"]}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    export(args.source, args.destination)
