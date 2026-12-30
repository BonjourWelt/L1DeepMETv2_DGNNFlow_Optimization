# Arithmetic and interface

## Two projections per node

Let $x_i$ be the 32-channel state at destination $i$. Splitting the EdgeConv weight matrix into $[A\ B]$ gives the message on a directed edge $j\to i$.

$$
m_{ji}=Ax_i+B(x_j-x_i)+b=(A-B)x_i+b+Bx_j.
$$

For a fixed destination the centre term $c_i=(A-B)x_i+b$ is constant across all incoming edges. The reducer can take the channel-wise maximum of $s_j=Bx_j$ first and then add $c_i$. For an empty neighbourhood the aggregate is zero before batch normalisation and the residual addition. The second layer uses the same adjacency rows with new weights and updated node states.

[compute.sv](../rtl/compute.sv) evaluates 64 projections together. For two activations $a,b$ and one column of coefficients $u,v$, the paired inner product is

$$
au+bv=(a+v)(b+u)-ab-uv.
$$

[rom.py](../model/rom.py) folds the coefficient product into the bias. The array shares the activation product across columns. Sixteen pairs cost $16(64+1)=1040$ runtime multiplications per node per layer. The direct edge map costs $32\times64=2048$ per directed edge. These counts cover the dense linear maps in EdgeConv.

Two pairs issue per cycle, giving an eight-cycle node interval for the projection array. The scheduler in [inference_core.sv](../rtl/inference_core.sv) can start blocks of up to 16 nodes from the next event during a first-pass reduction. Three input buffers, five adjacency slots and seven momentum slots let the encoder, graph passes and output head work on different events. The head consumes particle weights in input order.

## Integer reference

Model tensors and continuous features use signed 16-bit codes with ten fractional bits. The host takes the floor after scaling by 1024 and wraps to 16 bits. The projection path accumulates wide sums in the encoder, graph layers and first output layer. In EdgeConv the centre uses 40 bits, and a checked row-sum bound permits 28-bit signed neighbour storage. Two copies provide simultaneous reads for the maximum. The reducer drops ten fractional bits after adding the centre to the maximum.

The independent direct calculation in [fixed.py](../model/fixed.py) forms the full signed feature difference for every edge. It uses the same final rounding as the projection path. The DGNNFlow reference models the upstream product truncations and input conversion separately. The final projection logit saturates to signed 16 bits before the sigmoid lookup. [activations.py](../model/activations.py) builds the activation codes from the scalar functions with corrections for the fixed-point operators.

The two 48-bit accumulators compute $-\sum_i w_i(p_{x,i},p_{y,i})$. Weights and momentum codes each carry ten fractional bits. One output unit is $2^{-20}$ GeV.

## Graph and memory layout

The host accepts 1 to 400 particles and up to 3,000 directed edges. It connects each distinct pair in both directions when the squared distance in integer $(\eta,\phi)$ codes is at most 167,772. The radius is 0.4 with ordinary coordinate differences, including for $\phi$. The host builds these links before command submission.

Each destination of in-degree $d_i$ needs at least one word. With two source IDs per word the total is $R=\sum_i\max(1,\lceil d_i/2\rceil)$, bounded by 1,900. [host.hpp](../sim/host.hpp) reconstructs the graph from the quantised coordinates. [projection.cpp](../sim/projection.cpp) compares the resulting pairs with the Python reference before packing.

All records are little-endian. Bit zero is the least significant bit of each record. Write zero to reserved fields.

| Input region | Size | Contents |
| --- | ---: | --- |
| Header | 16 bytes | Four unsigned 32-bit fields in order, event tag, particle count $N$, word count $R$, reserved |
| Particles | $20N$ bytes | One 160-bit record per particle in input order |
| Adjacency | $4R$ bytes | Words grouped by destination in increasing node order |
| Padding | 0–63 bytes | Round up to the next 64-byte boundary |

| Particle bits | Encoding |
| --- | --- |
| 95:0 | Six signed 16-bit fields, low to high, $p_T/128$, $p_x/128$, $p_y/128$, $\eta$, $\phi$, PUPPI weight |
| 98:96 | Charge plus one, in the range 0–2 |
| 101:99 | Zero-based index of the absolute particle code in `[0, 6, 11, 13, 22, 45, 65]` |
| 121:102 and 141:122 | Unscaled $p_x$ and $p_y$, signed 20-bit with ten fractional bits, rounded to nearest with ties to even |
| 159:142 | Reserved |

The rounded momentum codes must lie in $[-524288,524287]$. Each 32-bit adjacency word uses bits 8:0 and 17:9 for two zero-based source IDs, bit 18 for the end of a destination and bits 31:19 for padding. Use 511 for an absent source. An isolated node occupies one terminating word with both IDs set to 511.

## Commands and completion

The [AXI master](../rtl/projection_axi.sv) takes 64-byte aligned input and output addresses on `cmd_src` and `cmd_dst`. Set `cmd_beats` to $\lceil(16+20N+4R)/64\rceil$. Hold all three fields stable while `cmd_valid` is high until `cmd_ready` accepts the command. The single-ID master splits read bursts at 4 KiB boundaries.

Reserve a separate 64-byte output slot per outstanding command. Only the low 16 bytes are written, with a 32-bit tag followed by signed 48-bit $m_x$ and $m_y$. The write response produces `finished` and `finished_tag` in command order. Keep both buffers reserved through the response.

Use validated packets. An address, header, graph or AXI error latches `fault` and stops new submissions. Discard the affected batch, drain or cancel outstanding transactions and apply synchronous active-high `rst` before resuming.
