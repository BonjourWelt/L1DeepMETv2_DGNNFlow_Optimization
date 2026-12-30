# L1DeepMETv2 · Node projection for DGNNFlow

This repository implements both EdgeConv layers of L1DeepMETv2 in SystemVerilog, from particle embeddings to the event's missing transverse momentum (MET). It moves the dense transforms from edges to nodes, reuses a projection array across layers and overlaps successive events.

The default experiment runs on a CPU with Python and Verilator. It reports **cycles, AXI transfers and relative throughput**. No FPGA part, clock or vendor tool is required.

[中文快速开始](docs/quickstart-zh.md) · [Arithmetic and interface](docs/design.md) · [Experiment protocol](docs/reproduction.md)

## Quick start

Use Python 3.10+, NumPy, Verilator 5, GNU Make and a C++20 compiler. Put `verilator`, `make` and `g++` on `PATH`. The build also recognises `verilator_bin` and `mingw32-make`. Run these commands from the repository root on a little-endian host.

```sh
python -m pip install -r requirements.txt
python run.py fetch
python -m unittest discover -s tests -v
python run.py prepare smoke
python run.py build projection -j 4
python run.py replay smoke --stress
```

The first run downloads 28 weight tensors and generates the ROMs locally. Twelve synthetic events exercise isolated particles, odd degrees, dense graphs and packet boundaries. The replay checks every weight and both MET components in serial, streaming and stalled AXI simulations.

## Reproduce the experiments

For the paired sample, draw 100 events from each of nine DELPHES files. The two scheduling modes use the same compiled RTL and input packets.

```sh
python run.py fetch --events
python run.py prepare paired
python run.py replay paired --stress -j 4
```

For full-sample RTL validation, replace `paired` with `full` in both commands. The [experiment protocol](docs/reproduction.md) also covers the optional **DGNNFlow HLS comparison**, offline inputs and the definition of a completion interval.

To evaluate MET against generator truth and the floating-point model, install [PyTorch](https://pytorch.org/get-started/locally/) 2 or later in the same Python environment. A CPU build is sufficient. This step uses the integer reference and runs independently of RTL replay.

```sh
python run.py evaluate --limit 50
python run.py evaluate --bootstrap 2000
```

## Source layout

| Path | Purpose |
| --- | --- |
| [rtl](rtl/) | Inference pipeline and 512-bit AXI4 master. Top module `projection_axi` |
| [model](model/) | Graph construction, fixed-point arithmetic, activation tables and ROM generation |
| [sim](sim/) | Host packing, AXI memory model and self-checking C++ testbenches |
| [tests](tests/) | Arithmetic, graph and input boundary tests |
| [tools](tools/) | Verified input retrieval, event selection, compilation, replay and physics evaluation |
| [fpga](fpga/) | Optional HLS and out-of-context synthesis scripts with caller-supplied constraints |

All fetched inputs, ROMs, simulations and reports stay under the ignored `build/` directory. A fresh checkout contains only source, tests, input checksums and documentation.

## Sources

- D. Maharaj et al., [DGNNFlow](https://arxiv.org/abs/2603.20364v2). The [SHARC Lab release](https://github.com/sharc-lab/DGNNFlow/tree/e34457987fc1c81c8a07e5c96f6eedd73eaa25bf) provides the model tensors and reference kernel.
- The [archived DELPHES release](https://github.com/submit-the-paper-1/DGNNFlow/tree/0c61c3597404f9e2758aa4a88c0a86d631320da5/L1DeepMETv2_SW/L1DeepMETv2/data_delphes) provides the processed top-quark pair events. Upstream files remain subject to their original terms.
- S. Winograd, *A new algorithm for inner product*, 1968. T. E. Pogue and N. Nicolici, [Fast inner-product algorithms and architectures for deep neural network accelerators](https://doi.org/10.1109/TC.2023.3334140), 2024.
