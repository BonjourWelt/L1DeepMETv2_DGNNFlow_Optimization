"""Build checked stimuli for the AXI testbenches from particles and released weights."""
from contextlib import ExitStack
import random

import numpy as np

from model.events import encode, events, synthetic, SEED
from model.fixed import Network, quantize
from model.rom import baseline_memory, images
from .build import BUILD
from .inputs import ARCHIVE, EVENT_HASH, WEIGHTS, check, verify


def initialise():
    verify()
    net = Network(WEIGHTS)
    images(net, BUILD / "projection")
    baseline_memory(net, BUILD / "memory.bin")
    return net


def emit(stream, tag, graph, net, direct=False):
    weights, _ = graph.predict(net)
    if direct:
        np.testing.assert_array_equal(weights, graph.predict(net, "direct")[0])
    n = len(weights)
    charge, category = np.divmod(graph.indices, 7)
    particles = np.c_[graph.features, charge, category, graph.momentum, weights]
    pairs = graph.edges[:len(graph.edges) // 2]
    print(tag, n, len(pairs), file=stream)
    np.savetxt(stream, particles, fmt="%d")
    np.savetxt(stream, pairs, fmt="%d")


def emit_baseline(stream, key, x, graph, net):
    # Encode categories so the unmodified baseline's lookup returns the same indices.
    raw = quantize(x)
    raw[:, 6] = np.array([1, 2, 11, 13, 22, 5, 6])[graph.indices % 7] * 1024
    f = raw[:, :6].copy()
    f[:, :3] //= 128
    weights, _ = net.predict(f, graph.indices, graph.edges, "baseline")
    pairs = graph.edges[:len(graph.edges) // 2]
    ordered = np.stack((pairs, pairs[:, ::-1]), axis=1).reshape(-1, 2)
    print(key, len(x), len(ordered), file=stream)
    np.savetxt(stream, raw, fmt="%d")
    np.savetxt(stream, ordered, fmt="%d")
    print(*weights, file=stream)


def prepare(sample):
    net = initialise()
    directory = BUILD / sample
    directory.mkdir(exist_ok=True)
    ready = directory / "ready"
    ready.unlink(missing_ok=True)
    if sample == "smoke":
        with (directory / "projection_0.dat").open("w") as f:
            for tag, x in enumerate(synthetic()):
                graph, error = encode(x)
                if error:
                    raise ValueError(error)
                emit(f, tag, graph, net, direct=True)
        ready.write_text(str(tag + 1))
        print(f"Checked {tag + 1} synthetic events against direct wide per-edge arithmetic.")
        return

    check(ARCHIVE, EVENT_HASH)
    counts = [0] * 9
    candidates = [{} for _ in counts]
    with ExitStack() as stack:
        streams = [stack.enter_context((directory / f"projection_{i}.dat").open("w"))
                   for i in range(9)]
        for i, key, x, _ in events(ARCHIVE):
            graph, error = encode(x)
            if error:
                continue
            if sample == "paired":
                if len(graph.edges):
                    candidates[i][key] = x
            else:
                emit(streams[i], counts[i], graph, net)
            counts[i] += 1
        if sum(counts) != 88179:
            raise ValueError(f"Unexpected accepted event count: {sum(counts)}")
        if sample == "paired":
            rng = random.Random(SEED)
            for i, group in enumerate(candidates):
                keys = rng.sample(sorted(group), 100)
                with (directory / f"baseline_{i}.dat").open("w") as f:
                    for tag, key in enumerate(keys):
                        x = group[key]
                        graph, _ = encode(x)
                        emit(streams[i], tag, graph, net, direct=True)
                        emit_baseline(f, key, x, graph, net)
            counts = [100] * 9
    ready.write_text(" ".join(map(str, counts)))
    print(f"Prepared {sample}: {sum(counts)} events in nine groups.")
