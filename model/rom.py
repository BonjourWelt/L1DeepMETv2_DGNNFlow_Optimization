"""Generate the inference memories and the DGNNFlow host weight buffer."""
import numpy as np

from .activations import ELU, SIGMOID


def pack(row, bits):
    mask = (1 << bits) - 1
    return "".join(f"{int(v) & mask:0{bits // 4}x}" for v in row[::-1])


def images(net, directory):
    directory.mkdir(exist_ok=True, parents=True)

    def write(name, lines):
        (directory / name).write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")

    def words(name, data):
        write(name, (f"{int(v) & 65535:04x}" for v in data))

    words("elu.hex", ELU[24576:32768])
    words("sigmoid.hex", SIGMOID[24576:40960])
    write("category_rom.memh", [pack(row, 16) for row in net.categories])
    for stem, key in [("cont", "embed_continuous_0"), ("output2", "output_2")]:
        words(stem + "_weights.memh", net.w[key + "_weight"])
        words(stem + "_bias.memh", net.w[key + "_bias"])
    for suffix, key in [("mean", "running_mean"), ("beta", "bias"), ("gamma", "weight")]:
        words(f"bn_{suffix}.memh", net.w["bn_all_" + key])
    words("bn_root.memh", net.root["bn_all"])
    if net.root["bn_all"].min() < 64:
        raise ValueError("Encoder divisor exceeds the restoring divider's quotient range")

    matrix, direct = [], []
    for name in ["encode_all_0", "conv_continuous_0_0_nn_0",
                 "conv_continuous_1_0_nn_0", "output_0"]:
        weights, bias = net.matrix(name)
        direct.extend([*weights.ravel(), *bias])
        if name.startswith("conv"):
            a, b = np.split(weights, 2, axis=1)
            if abs(b).sum(axis=1).max() * 32768 >= 2**27:
                raise ValueError("Neighbour projection exceeds signed 28-bit storage")
            weights = np.vstack([a - b, b])
            bias = np.r_[bias, np.zeros_like(bias)]
        # Pair adjacent features. The input product is shared across lanes in RTL.
        correction = (bias << 10) - (weights[:, ::2] * weights[:, 1::2]).sum(axis=1)
        for block in weights.reshape(-1, 8, 32):
            for k in range(0, 32, 2):
                pair = (block[:, k] & 0x3ffff) | ((block[:, k + 1] & 0x3ffff) << 18)
                matrix.append(pack(pair, 40))
        matrix.extend(pack(row, 40) for row in correction.reshape(-1, 8))
    for layer in range(2):
        key = f"conv_continuous_{layer}_1"
        if net.root[key].min() < 256 or net.root[key].max() >= 2048:
            raise ValueError("Residual divisor outside RTL range")
        direct.extend([*net.w[key + "_running_mean"], *net.root[key],
                       *net.w[key + "_weight"], *net.w[key + "_bias"]])
    if len(matrix) != 374 or len(direct) != 6000:
        raise ValueError("Unexpected parameter layout")
    write("matrix.hex", matrix)
    words("direct.hex", direct)


def baseline_memory(net, target):
    # One 32 KiB slot per HLS argument. Slots 1, 2 and 3 hold outputs, nodes and edges.
    groups = []
    for stem in ["embed_charge", "embed_pdgid", "embed_continuous_0",
                 "embed_categorical_0", "encode_all_0", "bn_all"]:
        groups.extend([[stem + "_" + key] for key in ("weight", "bias", "running_mean", "running_var")
                       if stem + "_" + key in net.w])
    for suffix in ["0_nn_0_weight", "0_nn_0_bias", "1_weight", "1_bias", "1_running_mean", "1_running_var"]:
        groups.append([f"conv_continuous_{layer}_{suffix}" for layer in range(2)])
    groups.extend([[f"output_{layer}_{key}"] for layer in (0, 2) for key in ("weight", "bias")])
    assert len(groups) == 22
    memory = bytearray(26 * 32768)
    for slot, names in enumerate(groups, start=4):
        payload = np.concatenate([net.w[k] for k in names]).astype("<i2").tobytes()
        start = slot * 32768
        memory[start:start + len(payload)] = payload
    target.write_bytes(memory)
