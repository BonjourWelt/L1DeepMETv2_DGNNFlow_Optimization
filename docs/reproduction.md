# Experiment protocol

The [quick start](../README.md#quick-start) builds the CPU simulator. The Python model, graph generator and SystemVerilog simulation have no device parameters. A tested environment used Python 3.12, NumPy 2.3.5 and Verilator 5.050 with GNU Make and a C++20 toolchain. On Windows the MSYS2 UCRT64 tools can be used from PowerShell.

## Inputs

`python run.py fetch` downloads just the model tensors. Add `--events` for the processed DELPHES archive and `--baseline` for the DGNNFlow HLS sources. [inputs.py](../tools/inputs.py) pins the revisions and archive digest. [inputs.sha256](../tools/inputs.sha256) lists the individual files. The event reader opens the two required tensor storage entries in each archive member without unpickling Python objects.

For offline use, point `--upstream` at the root of the [DGNNFlow checkout](https://github.com/sharc-lab/DGNNFlow/tree/e34457987fc1c81c8a07e5c96f6eedd73eaa25bf) containing `DGNNFlow_HW/`. Supply the [processed event archive](https://github.com/submit-the-paper-1/DGNNFlow/tree/0c61c3597404f9e2758aa4a88c0a86d631320da5/L1DeepMETv2_SW/L1DeepMETv2/data_delphes) as a compressed file. Set the two shell variables to your local paths.

```sh
python run.py fetch --upstream "$DGNNFLOW_ROOT" --archive "$EVENT_ARCHIVE" --baseline
```

The same digests apply to both paths. Use the original file bytes when checking out upstream sources. The fetcher reuses verified cache entries. All subsequent steps operate locally.

## Sample selection

| Sample | How to construct it | What it checks |
| --- | --- | --- |
| `smoke` | Twelve seeded synthetic events including a singleton and a 55-node complete graph | Wide arithmetic, padding, ingestion limits and AXI handshakes |
| `paired` | Sort eligible event keys within each source file. Draw 100 without replacement per file using Python `random.Random(20261227)` in file order from 0 through 8 | Event scheduling, memory traffic and optional HLS comparison on matched graphs |
| `full` | Preserve archive order within each file and apply the [interface bounds](design.md#graph-and-memory-layout) | Every accepted particle weight and MET component |

The event archive contains 88,338 events. The reader checks the count and unique keys. The interface admits 88,179 events. The paired sample additionally requires at least one edge for the upstream kernel. Both the smoke and paired preparations cross-check the projected weight codes against direct wide per-edge evaluation.

```sh
python run.py fetch --events
python run.py prepare paired
python run.py replay paired --stress -j 4
python run.py prepare full
python run.py replay full -j 4
```

`prepare` creates ROMs, the reference weight buffer and test vectors. Rebuild after RTL or C++ edits and prepare again after changing input encoding or integer arithmetic. Full replay processes the complete sample twice and can take substantially longer than the paired run. The `-j` option controls independent simulation processes during replay and compilation jobs during build.

## What the simulator measures

Both designs use [the same AXI memory model](../sim/axi.hpp). The default model permits a first read beat one cycle after an address handshake and a write response one cycle after the last write beat. It checks burst boundaries, stalled requests, write strobes and data visibility. Graph construction and packet packing run on the host before the simulated commands.

- **Serial** submits a descriptor on the cycle after the preceding write response.
- **Streaming** keeps the next descriptor valid whenever work remains. The RTL controls admission with `cmd_ready`.
- **Stress** adds deterministic channel stalls and delayed responses. Input buffers start one beat before a 4 KiB boundary to exercise burst splitting.
- **DGNNFlow** uses AXI-Lite control. A separate cold invocation of each group's first graph loads and checks the weights. The measured run starts with those weights resident.

Projection latency runs from descriptor acceptance to the write response. DGNNFlow latency runs from the first per-event control operation to `ap_done`. For an unstalled serial projection with $N$ particles and $R$ adjacency words, the testbench checks the latency in cycles against

$$
262+48N+2R+\max(0,R-15N-131).
$$

The final term accounts for dense inputs whose adjacency stream outlasts particle encoding. Streaming overlaps work on successive events, so the command latency and the interval between completions are reported separately.

For each mode, subtract consecutive completion timestamps **within** each group. Pool all such differences and divide by their count. The paired run has $9\times99=891$ intervals. Throughput in events per cycle is the reciprocal of this mean. The fill-and-drain rate divides total events by the sum of inclusive group durations from first command to last completion. Mean in-degree is $E/N$ with $E$ directed edges.

For bus occupancy, divide total input record bytes by 64 times the read-beat count. Projection uses $16+20N+4R$ record bytes. DGNNFlow has $16N$ bytes of particles and $16E$ bytes of edge accesses across two graph loads. The traces and logs for each mode and group are written under `build/<sample>/`.

## Physics evaluation

Install PyTorch 2+ for CPU inference. The comparison uses the same tensors as the integer path. PyTorch Geometric is optional and the evaluator needs no training step.

```sh
python run.py fetch --events
python run.py evaluate --limit 50
python run.py evaluate --bootstrap 2000
```

**Projection** uses the final integer arithmetic and rounded unscaled momenta. **Float** keeps particles with $|p_T|,|p_x|,|p_y|\leq500$ GeV and builds a floating-point radius graph with $\Delta R<0.4$. **Same graph** evaluates the floating-point network on the particles and links used by Projection. **PUPPI** uses the stored particle weights directly.

The retrospective analysis gives each accepted event equal weight across all nine files. Files 3 and 7 also supply the selection sample for the arithmetic comparison. The evaluator narrows one stage at a time in the encoder, edge computations or first output layer, then counts changed weights and recomputes MET. It also reports coverage by reference MET, the floating-point error for excluded events and the subset with saturated logits.

For estimate $m$ and reference $q$, the vector RMSE is $\sqrt{\langle\|m-q\|^2\rangle}$. The median, P95 and P99 use the error magnitude. For $\|q\|\geq20$ GeV the response is $\langle m\cdot q/\|q\|^2\rangle$. The parallel and perpendicular widths use the interquartile range of signed residuals divided by 1.349. Bias is the absolute deviation of mean response from one.

Sort accepted events by key and resample common event indices with replacement using NumPy `default_rng(20261227)`. The 95% intervals use the 2.5th and 97.5th percentiles of the paired resamples. Ratios divide Projection by Float. Differences subtract Float from Projection. The same procedure runs within each reference-MET bin.

## Optional DGNNFlow comparison

Generating reference RTL requires Vitis HLS. The wrapper and signal probes follow the 2026.1 kernel interface. Set `PART` and `PERIOD_NS` in your shell to your own synthesis constraints. The scripts require both values explicitly. The HLS schedule and generated signal names can vary with the tool version and constraints.

```sh
python run.py fetch --baseline --events
python run.py prepare paired
python run.py build projection -j 4
python run.py hls --part "$PART" --period-ns "$PERIOD_NS"
python run.py build baseline -j 4
python run.py replay paired --baseline --stress -j 4
```

The HLS step regenerates `build/hls/native/syn/verilog/` from the released source. It uses a single 512-bit memory interface. If the same kernel RTL already exists locally, place its Verilog and initialisation files in that directory and skip `hls`.

The paired inputs preserve connectivity and map particle types to matching embedding indices for the original lookup. Each design checks its outputs against its own integer arithmetic. DGNNFlow writes one weight per particle. Projection checks every internal weight and writes one MET result per event. The relative throughput compares these two command interfaces under the shared AXI model.

## Optional synthesis

With Vivado on `PATH`, the registered fixtures in [fpga](../fpga/) support independent out-of-context runs. The baseline requires the generated HLS files. Pass the same constraints to both designs for a matched comparison.

```sh
python run.py synth projection --part "$PART" --period-ns "$PERIOD_NS"
python run.py synth baseline --part "$PART" --period-ns "$PERIOD_NS"
```

Add `--hints` to the projection command to enable optional memory and arithmetic mapping attributes. These directives are off by default. Synthesis reports remain local under `build/synthesis/`.
