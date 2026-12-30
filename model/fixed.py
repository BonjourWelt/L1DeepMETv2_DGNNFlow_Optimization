"""Integer inference. Array values are signed codes with ten fractional bits."""
import math

import numpy as np

from .activations import ELU, SIGMOID


def wrap(x):
    return (x + 32768) % 65536 - 32768


def quantize(x):
    return wrap(np.floor(np.asarray(x, dtype=np.float64) * 1024).astype(np.int64))


def roots(var):
    # Round sqrt(var / 1024) to the nearest code without floating-point ties.
    n = 1024 * var
    r = np.array([math.isqrt(int(v)) for v in n])
    return r + (n > r * r + r)


def maximum(messages, dst, n):
    result = np.full((n, 32), -(1 << 60), dtype=np.int64)
    np.maximum.at(result, dst, messages)
    result[np.bincount(dst, minlength=n) == 0] = 0
    return result


class Network:
    def __init__(self, directory):
        self.raw = {f.stem.removeprefix("graphnet_"): np.fromfile(f, dtype="<f4")
                    for f in directory.glob("graphnet_*.bin") if "tracked" not in f.name}
        self.w = {name: quantize(tensor) for name, tensor in self.raw.items()}
        self.root = {k.removesuffix("_running_var"): roots(v)
                     for k, v in self.w.items() if k.endswith("_running_var")}
        charge, category = np.divmod(np.arange(21), 7)
        embedding = np.c_[self.w["embed_charge_weight"].reshape(3, 8)[charge],
                          self.w["embed_pdgid_weight"].reshape(7, 8)[category]]
        self.categories = ELU[self.linear(embedding, "embed_categorical_0") + 32768]

    def matrix(self, name):
        b = self.w[name + "_bias"]
        return self.w[name + "_weight"].reshape(len(b), -1), b

    def linear(self, x, name, wide=False):
        weights, bias = self.matrix(name)
        if wide:
            return wrap((x @ weights.T >> 10) + bias)
        return wrap(bias + ((x[:, None, :] * weights) >> 10).sum(axis=2))

    def batch_norm(self, x, name):
        scaled = (x - self.w[name + "_running_mean"]) * 1024
        quotient = wrap(np.sign(scaled) * (abs(scaled) // self.root[name]))
        return wrap((quotient * self.w[name + "_weight"] >> 10) + self.w[name + "_bias"])

    def messages(self, h, edges, layer, mode):
        src, dst = edges.T
        name = f"conv_continuous_{layer}_0_nn_0"
        weights, bias = self.matrix(name)
        if mode == "projection":
            a, b = np.split(weights, 2, axis=1)
            centre = h @ (a - b).T + (bias << 10)
            neighbour = h @ b.T
            wide = centre + maximum(neighbour[src], dst, len(h))
            wide[np.bincount(dst, minlength=len(h)) == 0] = 0
        elif mode == "direct":
            # Independent wide per-edge oracle, including the full signed difference.
            joined = np.c_[h[dst], h[src] - h[dst]]
            wide = maximum(joined @ weights.T + (bias << 10), dst, len(h))
        elif mode == "narrow":
            joined = np.c_[h[dst], wrap(h[src] - h[dst])]
            # Avoid an E x 32 x 64 temporary for large events.
            result = np.broadcast_to(bias, (len(dst), 32)).copy()
            for i, col in enumerate(joined.T):
                result += col[:, None] * weights[:, i] >> 10
            return maximum(wrap(result), dst, len(h))
        else:
            raise ValueError(mode)
        return wrap(wide >> 10)

    def predict(self, features, indices, edges, variant="projection"):
        """Return weight codes and the number of clipped final logits."""
        baseline = variant == "baseline"
        if variant not in ("projection", "direct", "encoder", "edges", "head", "baseline"):
            raise ValueError(variant)
        continuous = ELU[self.linear(features, "embed_continuous_0") + 32768]
        x = np.c_[self.categories[indices], continuous]
        x = self.linear(x, "encode_all_0", not baseline and variant != "encoder")
        h = self.batch_norm(ELU[x + 32768], "bn_all")
        mode = "narrow" if baseline or variant == "edges" else (
            "direct" if variant == "direct" else "projection")
        for layer in range(2):
            agg = self.messages(h, edges, layer, mode)
            h = wrap(h + self.batch_norm(agg, f"conv_continuous_{layer}_1"))
        hidden = self.linear(h, "output_0", not baseline and variant != "head")
        products = ELU[hidden + 32768] * self.w["output_2_weight"]
        logits = (products >> 10).sum(axis=1) + self.w["output_2_bias"][0]
        code = wrap(logits) if baseline else np.clip(logits, -32768, 32767)
        return SIGMOID[code + 32768], np.count_nonzero(logits != code)
