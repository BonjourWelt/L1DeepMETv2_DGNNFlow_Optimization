"""Replay independent file groups and pool completion intervals within groups."""
from concurrent.futures import ThreadPoolExecutor
import csv
import subprocess

import numpy as np

from .build import BUILD, simulator


def simulate(task):
    sample, group, mode, count = task
    design = "baseline" if mode == "baseline" else "projection"
    binary = simulator(design)
    if not binary.is_file():
        raise SystemExit(f"Run python run.py build {design} first.")
    directory = BUILD / sample
    output = directory / f"{mode}_{group}.csv"
    args = [binary, mode, directory / f"{design}_{group}.dat", output]
    if design == "baseline":
        args.append(BUILD / "memory.bin")
    log = output.with_suffix(".log")
    with log.open("w") as stream:
        status = subprocess.run(args, cwd=binary.parent, stdout=stream, stderr=subprocess.STDOUT)
    if status.returncode or "PASS " not in log.read_text():
        raise RuntimeError(f"Simulation failed. See {log}")
    result = read_trace(output, mode, count)
    print(f"{group+1:2}  {mode:9}  {count} events checked", flush=True)
    return result


def read_trace(output, mode, count):
    with output.open(newline="") as stream:
        rows = list(csv.DictReader(stream))
    if mode == "baseline":
        if [row["cold"] for row in rows] != ["1"] + ["0"] * count:
            raise ValueError("Expected a separate weight-loading replay of the first event")
        rows = rows[1:]
    if len(rows) != count:
        raise ValueError(f"Unexpected event count in {output}")
    result = {k: np.array([int(row[k]) for row in rows], dtype=np.int64)
              for k in rows[0] if k != "event"}
    if mode == "baseline":
        result["cmd"] = result["control"]
        np.testing.assert_array_equal(result["rb"], result["N"] + 2 * result["E"])
        np.testing.assert_array_equal(result["wb"], result["N"])
    else:
        np.testing.assert_array_equal(result["idx"], np.arange(count))
        required = (16 + 20 * result["N"] + 4 * result["rows"] + 63) // 64
        np.testing.assert_array_equal(result["rb"], required)
        np.testing.assert_array_equal(result["met"], result["last"] + 2)
    result["latency"] = result["done"] - result["cmd"]
    result["interval"] = np.diff(result["done"])
    if np.any(result["interval"] <= 0):
        raise ValueError("Non-increasing completion cycle")
    if mode == "serial":
        np.testing.assert_array_equal(result["cmd"][1:], result["done"][:-1] + 1)
        n, words = result["N"], result["rows"]
        # Very dense graphs can take longer to ingest than to encode.
        expected = 262 + 48 * n + 2 * words + np.maximum(0, words - 15 * n - 131)
        np.testing.assert_array_equal(result["latency"], expected)
    return result


def replay(args):
    ready = BUILD / args.sample / "ready"
    if not ready.is_file():
        raise SystemExit(f"Run python run.py prepare {args.sample} first.")
    counts = list(map(int, ready.read_text().split()))
    if not counts or min(counts) < 2:
        raise ValueError("Expected at least two events per file group")
    modes = ["serial", "stream"]
    if args.stress:
        modes.append("stress")
    if args.baseline:
        if args.sample != "paired":
            raise SystemExit("The HLS comparison uses the paired sample.")
        modes.append("baseline")
    tasks = [(args.sample, g, mode, n) for mode in modes for g, n in enumerate(counts)]
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        traces = list(pool.map(simulate, tasks))
    runs = {mode: traces[i * len(counts):(i + 1) * len(counts)] for i, mode in enumerate(modes)}
    summarize(runs, counts)


def summarize(runs, counts):
    projections = runs["serial"]
    nodes = sum(g["N"].sum() for g in projections)
    directed = sum(g["E"].sum() for g in projections)
    print(f"Graph workload: {nodes:,} nodes, {directed:,} directed edges")
    print(f"EdgeConv products per layer, direct / projected: "
          f"{2048 * directed:,} / {1040 * nodes:,} ({2048 * directed / (1040 * nodes):.2f}x)")
    rates, batches = {}, {}
    for mode, groups in runs.items():
        for ref, trace in zip(runs["serial"], groups):
            for k in (["N", "E"] if mode == "baseline" else ["N", "E", "mx", "my"]):
                np.testing.assert_array_equal(ref[k], trace[k])
        interval = np.concatenate([g["interval"] for g in groups])
        latency = np.concatenate([g["latency"] for g in groups])
        batches[mode] = sum(counts) / sum(g["done"][-1] - g["cmd"][0] + 1 for g in groups)
        rates[mode] = 1 / interval.mean()
        print(f"{mode:9}  {interval.sum():,} cycles / {len(interval):,} intervals, "
              f"mean interval {interval.mean():,.2f} cycles, latency mean / P99 "
              f"{latency.mean():.3f} / {np.quantile(latency, .99):.3f} cycles")
        if mode != "stress":
            reads = np.concatenate([g["rb"] for g in groups])
            if mode == "baseline":
                payload = 16 * (nodes + directed)
            else:
                payload = 16 * sum(counts) + 20 * nodes + 4 * sum(g["rows"].sum() for g in groups)
            print(f"           mean AXI reads {reads.mean():.2f} beats/event, "
                  f"record bytes / read bus bytes {payload / (64 * reads.sum()):.2%}")
    print(f"Streaming / serial throughput: {rates['stream']/rates['serial']:.2f}x")
    if "baseline" in runs:
        for mode in ("serial", "stream"):
            print(f"{mode} / DGNNFlow throughput: {rates[mode]/rates['baseline']:.2f}x "
                  f"({batches[mode]/batches['baseline']:.2f}x including fill and drain)")
        original = runs["baseline"]
        serial = runs["serial"]
        degree = np.concatenate([g["E"] / g["N"] for g in serial])
        base = np.concatenate([g["latency"] for g in original])
        accel = np.concatenate([g["latency"] for g in serial])
        for low, high in zip([0, 2, 4, 6, 8, 10], [2, 4, 6, 8, 10, np.inf]):
            selected = (degree > low) & (degree <= high)
            if not selected.any():
                continue
            print(f"Mean in-degree ({low}, {high}], {selected.sum()} events, "
                  f"serial latency ratio {base[selected].sum()/accel[selected].sum():.2f}x")
