"""Read raw tensor storage without unpickling PyTorch objects. Keep archive order."""
from dataclasses import dataclass
import io
import re
import tarfile
import zipfile

import numpy as np

from .fixed import quantize

TYPES = np.array([0, 6, 11, 13, 22, 45, 65])
SEED = 20261227


def events(archive):
    seen = set()
    with tarfile.open(archive, "r|gz") as tar:
        for entry in tar:
            match = re.fullmatch(r"processed/(TTbar_file([0-8])_event\d+)\.pt", entry.name)
            if not match:
                continue
            key, group = match.groups()
            if key in seen or not entry.isfile():
                raise ValueError(f"Unexpected archive member: {key}")
            seen.add(key)
            with zipfile.ZipFile(io.BytesIO(tar.extractfile(entry).read())) as pt:
                x = np.frombuffer(pt.read(key + "/data/0"), "<f4").reshape(-1, 8)
                q = np.frombuffer(pt.read(key + "/data/2"), "<f4").astype(np.float64)
            if q.shape != (2,) or not np.isfinite(q).all() or not np.isfinite(x).all():
                raise ValueError(f"Invalid event: {key}")
            yield int(group), key, x, q
    if len(seen) != 88338:
        raise ValueError(f"Expected nine TTbar file groups, got {len(seen)} events")


def synthetic():
    """Small, deterministic graphs exercising empty rows, padding and dense neighbourhoods."""
    rng = np.random.default_rng(SEED)
    for n in (1, 3, 12, 24, 50, 33, 55, 64, 16, 7, 20, 45):
        pt = rng.uniform(1, 240, n)
        eta = rng.uniform(-1.5, 1.5, n)
        phi = rng.uniform(-1, 1, n)
        if n == 3:
            eta, phi = np.array([0, .125, 2]), np.array([0, .125, 1])
        if n == 55:
            eta[:] = phi[:] = 0
        yield np.column_stack((pt, pt * np.cos(phi), pt * np.sin(phi), eta, phi,
                               rng.random(n), rng.choice(TYPES, n), rng.integers(-1, 2, n))).astype("<f4")


def edges(coords, floating=False):
    u, v = np.triu_indices(len(coords), 1)
    diff = coords[u] - coords[v]
    distance = (diff * diff).sum(axis=1)
    keep = distance < np.float32(.4)**np.float32(2) if floating else distance <= 167772
    pairs = np.column_stack((u[keep], v[keep]))
    return np.concatenate((pairs, pairs[:, ::-1]))


def categories(x):
    types = abs(x[:, 6])
    if not np.isin(types, TYPES).all() or not np.isin(x[:, 7], [-1, 0, 1]).all():
        raise ValueError("Invalid DELPHES particle type or charge")
    return np.searchsorted(TYPES, types) + (x[:, 7].astype(np.int64) + 1) * 7


@dataclass
class Graph:
    features: np.ndarray
    indices: np.ndarray
    momentum: np.ndarray
    edges: np.ndarray

    def predict(self, network, variant="projection"):
        return network.predict(self.features, self.indices, self.edges, variant)


def encode(x):
    if not 1 <= len(x) <= 400:
        return None, "nodes"
    momentum = np.rint(x[:, 1:3].astype(np.float64) * 1024).astype(np.int64)
    features = x[:, :6].copy()
    features[:, :3] /= 128
    features = quantize(features)
    graph = edges(features[:, 3:5])
    overflow = np.any((momentum < -524288) | (momentum >= 524288))
    if len(graph) > 3000 or overflow:
        return None, "both" if overflow and len(graph) > 3000 else ("momentum" if overflow else "edges")
    return Graph(features, categories(x), momentum, graph), ""
