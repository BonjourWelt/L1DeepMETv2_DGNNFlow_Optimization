"""Equal-weight DELPHES evaluation. PyTorch is needed only by the Float comparator."""
from collections import Counter
from itertools import islice

import numpy as np

from model.events import SEED, categories, edges, encode, events
from model.fixed import Network
from .inputs import ARCHIVE, EVENT_HASH, WEIGHTS, check, verify

METRICS = ["RMSE", "median", "P95", "P99", "parallel", "perpendicular", "response", "bias"]


def float_predictor(net):
    # Functional form of the released two-layer network. Both paths use the
    # same 28 tensors. No PyG installation or checkpoint deserialisation.
    import torch
    from torch.nn import functional as fn
    torch.set_num_threads(1)
    w = {k: torch.from_numpy(v) for k, v in net.raw.items()}

    def linear(x, key):
        return fn.linear(x, w[key + "_weight"].view(-1, x.shape[1]), w[key + "_bias"])

    def bn(x, key):
        return fn.batch_norm(x, w[key + "_running_mean"], w[key + "_running_var"],
                             w[key + "_weight"], w[key + "_bias"], training=False)

    def predict(x, links):
        if not len(x):
            return np.zeros(2)
        charge, pdg = np.divmod(categories(x), 7)
        ids = torch.cat([w["embed_charge_weight"].view(3, 8)[charge],
                         w["embed_pdgid_weight"].view(7, 8)[pdg]], dim=1)
        data = torch.tensor(x[:, :6])
        data[:, :3] /= 128
        joined = torch.cat([fn.elu(linear(ids, "embed_categorical_0")),
                            fn.elu(linear(data, "embed_continuous_0"))], dim=1)
        h = bn(fn.elu(linear(joined, "encode_all_0")), "bn_all")
        src, dst = torch.from_numpy(links.T.astype(np.int64, copy=False))
        for layer in range(2):
            prefix = f"conv_continuous_{layer}_"
            message = linear(torch.cat([h[dst], h[src] - h[dst]], dim=1), prefix + "0_nn_0")
            agg = torch.zeros_like(h)
            agg.scatter_reduce_(0, dst[:, None].expand_as(message), message, "amax", include_self=False)
            h = h + bn(agg, prefix + "1")
        weights = torch.sigmoid(linear(fn.elu(linear(h, "output_0")), "output_2"))
        return -weights.numpy().ravel().astype(np.float64) @ x[:, 1:3]

    return predict


def metrics(m, q):
    error = m - q
    norm = np.linalg.norm(error, axis=1)
    length = np.linalg.norm(q, axis=1)
    mask = length >= 20
    result = [np.sqrt(np.mean(norm**2)), *np.percentile(norm, [50, 95, 99])]
    if not mask.any():
        return np.array(result + [np.nan] * 4)
    unit = q[mask] / length[mask, None]
    parallel = (error[mask] * unit).sum(axis=1)
    perpendicular = (error[mask] * unit[:, ::-1] * [-1, 1]).sum(axis=1)
    response = np.mean(1 + parallel / length[mask])

    def width(x):
        low, high = np.percentile(x, [25, 75])
        return (high - low) / 1.349

    return np.array(result + [width(parallel), width(perpendicular), response, abs(response - 1)])


def intervals(projected, reference, q, repeats):
    rng = np.random.default_rng(SEED)
    draws = []
    for _ in range(repeats):
        idx = rng.integers(0, len(q), len(q))
        p = metrics(projected[idx], q[idx])
        f = metrics(reference[idx], q[idx])
        with np.errstate(invalid="ignore", divide="ignore"):
            draws.append(np.r_[p[:6] / f[:6], (p - f)[[0, 6, 7]]])
    ci = np.percentile(draws, [2.5, 97.5], axis=0)
    labels = [name + " ratio" for name in METRICS[:6]] + ["RMSE delta", "response delta", "bias delta"]
    for label, bounds in zip(labels, ci.T):
        if np.isfinite(bounds).all():
            print(f"  {label:22} [{bounds[0]: .6f}, {bounds[1]: .6f}]")


def evaluate(args):
    if args.bootstrap < 0:
        raise SystemExit("Choose a non-negative resample count.")
    verify()
    check(ARCHIVE, EVENT_HASH)
    net = Network(WEIGHTS)
    float_met = float_predictor(net)
    rejected = Counter()
    accepted = []
    rejected_truth = []
    rejected_errors = []
    selection = []
    changed = Counter()
    selection_nodes = 0
    for group, key, x, q in islice(events(ARCHIVE), args.limit):
        graph, reason = encode(x)
        keep = (np.abs(x[:, :3]) <= 500).all(axis=1)
        rows = x if keep.all() else x[keep]
        links = edges(rows[:, 3:5], floating=True)
        if reason:
            rejected[reason] += 1
            rejected_truth.append(np.linalg.norm(q))
            delta = float_met(rows, links) - q
            rejected_errors.append(delta @ delta)
            continue
        weight, clips = graph.predict(net)
        m = -(weight @ graph.momentum) / 2**20
        matched = float_met(x, graph.edges)
        deployed = matched if keep.all() and np.array_equal(links, graph.edges) else float_met(rows, links)
        puppi = -x[:, 5].astype(np.float64) @ x[:, 1:3]
        accepted.append((key, q, m, deployed, matched, puppi, clips))
        if group in (3, 7):
            selection_nodes += len(x)
            errors = [np.sum((m - q)**2)]
            for variant in ("encoder", "edges", "head"):
                code, _ = graph.predict(net, variant)
                changed[variant] += int(np.count_nonzero(code != weight))
                delta = -(code @ graph.momentum) / 2**20 - q
                errors.append(delta @ delta)
            selection.append(errors)
        if len(accepted) % 10000 == 0:
            print("Accepted", len(accepted), flush=True)
    if not accepted:
        raise ValueError("Empty acceptance set")
    if args.limit is None and (len(accepted) != 88179 or len(selection) != 19612):
        raise ValueError("Unexpected acceptance or selection sample")
    # Stable order makes paired bootstrap draws independent of archive traversal.
    accepted.sort(key=lambda r: r[0])
    _, q, projected, deployed, matched, puppi, clips = map(np.asarray, zip(*accepted))
    print(f"Accepted {len(q)}, rejected {dict(rejected)}")
    if rejected_errors:
        print(f"Float RMSE on rejected events: {np.sqrt(np.mean(rejected_errors)):.6f} GeV")
    print(" " * 13, " ".join(f"{name:>13}" for name in METRICS))
    for name, value in zip(("Projection", "Float", "Same graph", "PUPPI"),
                           (projected, deployed, matched, puppi)):
        print(f"{name:13}", " ".join(f"{v:13.6f}" for v in metrics(value, q)))
    if selection:
        print(f"Selection ({len(selection)} events), RMSE for wide / narrow encoder / "
              "narrow edges / narrow head:", np.sqrt(np.mean(selection, axis=0)))
        print(f"Changed weights out of {selection_nodes} particles: {dict(changed)}")
    if args.bootstrap:
        print("Paired percentile intervals (95%)")
        intervals(projected, deployed, q, args.bootstrap)
    truth = np.linalg.norm(q, axis=1)
    print(f"Events used for response and widths: {(truth >= 20).sum()}")
    limits = [0, 20, 50, 100, 200, 400, np.inf]
    rejected_truth = np.asarray(rejected_truth)
    for left, right in zip(limits, limits[1:]):
        use = (truth >= left) & (truth < right)
        lost = np.sum((rejected_truth >= left) & (rejected_truth < right))
        print(f"Reference MET [{left}, {right}) GeV, accepted {use.sum()}/{use.sum() + lost}")
        if args.bootstrap and use.any():
            intervals(projected[use], deployed[use], q[use], args.bootstrap)
    saturated = clips > 0
    if saturated.any():
        square = ((projected - q)**2).sum(axis=1)
        print("Events with saturation / squared error fraction:",
              saturated.sum(), square[saturated].sum() / square.sum())
        print(f"Saturated events above response threshold: {(saturated & (truth >= 20)).sum()}")
        for name, m in zip(("Projection", "Float", "Same graph"), (projected, deployed, matched)):
            print(f"{name} response in saturation subset:", metrics(m[saturated], q[saturated])[6])
