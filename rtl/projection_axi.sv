// AXI4 memory master, one ID, 64-byte aligned addresses. Descriptor valid/ready.
// 16-byte LE header = tag, N, row_words, reserved; then N x 20 B and R x 4 B.
// Packed particles: feature[101:0], px[19:0], py[19:0], 18 zero bits.
// Rows: ids[17:0], row_end, 13 zero bits. Output: tag, mx, my (16 bytes).
// Validated input only. Faults latch until reset. Discard outstanding work on fault.
module projection_axi
    (input clk,
     input rst,
     input cmd_valid,
     output cmd_ready,
     input [63 : 0] cmd_src,
     input [63 : 0] cmd_dst,
     input [8 : 0] cmd_beats,
     output reg fault,
     output finished,
     output [31 : 0] finished_tag,
     output [63 : 0] m_axi_mem_ARADDR,
     output [7 : 0] m_axi_mem_ARLEN,
     output [2 : 0] m_axi_mem_ARSIZE,
     output [1 : 0] m_axi_mem_ARBURST,
     output m_axi_mem_ARVALID,
     input m_axi_mem_ARREADY,
     input [511 : 0] m_axi_mem_RDATA,
     input [1 : 0] m_axi_mem_RRESP,
     input m_axi_mem_RLAST,
     input m_axi_mem_RVALID,
     output m_axi_mem_RREADY,
     output [63 : 0] m_axi_mem_AWADDR,
     output [7 : 0] m_axi_mem_AWLEN,
     output [2 : 0] m_axi_mem_AWSIZE,
     output [1 : 0] m_axi_mem_AWBURST,
     output m_axi_mem_AWVALID,
     input m_axi_mem_AWREADY,
     output [511 : 0] m_axi_mem_WDATA,
     output [63 : 0] m_axi_mem_WSTRB,
     output m_axi_mem_WLAST,
     output m_axi_mem_WVALID,
     input m_axi_mem_WREADY,
     input m_axi_mem_BVALID,
     input [1 : 0] m_axi_mem_BRESP,
     output m_axi_mem_BREADY,
     output weight_valid,
     output [15 : 0] weight,
     output [8 : 0] node,
     output [31 : 0] out_tag,
     output trace_row,
     output [8 : 0] trace_dst,
     output [17 : 0] trace_sources,
     output first_particle,
     output graph_done,
     output met_valid);
  localparam IDLE = 0, HDR = 1, PART = 2, ROWS = 3;
  reg [1 : 0] state, fill;
  reg [511 : 0] lo, hi;
  reg [3 : 0] pos;
  reg [8 : 0] np, beats, remain;
  reg [10 : 0] nr;
  reg [31 : 0] tag;
  reg [63 : 0] addr;
  reg [6 : 0] inflight;
  reg first;
  wire [6 : 0] boundary = 7'd64 - {1'b0, addr[11 : 6]};
  wire [6 : 0] burst = remain < boundary ? remain[6 : 0] : boundary;
  assign m_axi_mem_ARADDR = addr;
  assign m_axi_mem_ARLEN = {1'b0, burst} - 8'd1;
  assign m_axi_mem_ARSIZE = 6;
  assign m_axi_mem_ARBURST = 1;
  assign m_axi_mem_ARVALID = (remain != 0 && inflight == 0);
  assign m_axi_mem_RREADY = (inflight != 0 && fill < 2);
  wire fetch = m_axi_mem_ARVALID && m_axi_mem_ARREADY;
  wire push = m_axi_mem_RREADY && m_axi_mem_RVALID;

  reg [63 : 0] dst[0 : 15];
  reg [4 : 0] head, tail;
  assign cmd_ready = state == IDLE && (tail - head) < 16 && !fault && !rst;
  wire issue = cmd_ready && cmd_valid;
  wire [1023 : 0] window = {hi, lo};
  wire [159 : 0] item = window >> {pos, 5'b0};
  wire present = fill != 0;
  wire decode = state == HDR && present;
  wire vin = state == PART && present && (pos <= 11 || fill == 2);
  wire rv = state == ROWS && present;
  wire ready, row_ready, reject, graph_bad;
  wire eat = vin && ready;
  wire row = rv && row_ready;
  wire [4 : 0] advance = {1'b0, pos} + (state == PART ? 5'd5 : 5'd1);
  wire pop = (eat || row) && advance[4];
  wire final_row = row && (nr == 1);
  assign first_particle = eat && first;
  wire [31 : 0] nfield = lo[63 : 32], rfield = lo[95 : 64];
  wire [13 : 0] total = 14'd19 + {5'b0, nfield[8 : 0]} * 5 + {3'b0, rfield[10 : 0]};
  wire bad_header = (nfield == 0 || nfield > 400 || rfield < nfield || rfield > 1900 ||
                     total[13 : 4] != beats);
  always @(posedge clk) begin
    if (rst) begin
      head <= 0;
      tail <= 0;
      state <= IDLE;
      remain <= 0;
      inflight <= 0;
      fill <= 0;
      pos <= 0;
      fault <= 0;
    end else begin
      if (issue) begin
        if (cmd_src[5 : 0] != 0 || cmd_dst[5 : 0] != 0 || cmd_beats == 0 || cmd_beats > 244)
          fault <= 1;
        addr <= cmd_src;
        remain <= cmd_beats;
        beats <= cmd_beats;
        state <= HDR;
        first <= 1;
        dst[tail[3 : 0]] <= cmd_dst;
        tail <= tail + 1;
      end
      if (fetch) begin
        inflight <= burst;
        remain <= remain - burst;
        addr <= addr + {burst, 6'b0};
      end
      if (push) begin
        if (m_axi_mem_RRESP != 0 || m_axi_mem_RLAST != (inflight == 1)) fault <= 1;
        inflight <= inflight - 1;
      end
      if (pop) begin
        if (fill == 2)
          lo <= hi;
        else if (push)
          lo <= m_axi_mem_RDATA;
      end else if (push) begin
        if (fill == 0)
          lo <= m_axi_mem_RDATA;
        else
          hi <= m_axi_mem_RDATA;
      end
      if (push != pop) fill <= push ? fill + 1 : fill - 1;
      if (decode) begin
        if (bad_header) fault <= 1;
        state <= PART;
        np <= nfield[8 : 0];
        nr <= rfield[10 : 0];
        tag <= lo[31 : 0];
        pos <= 4;
      end
      if (eat || row) pos <= advance[3 : 0];
      if (eat) begin
        first <= 0;
        np <= np - 1;
        if (np == 1) state <= ROWS;
      end
      if (row) nr <= nr - 1;
      if (final_row) begin
        if (remain != 0 || inflight != 0 || fill != 1 || graph_bad) fault <= 1;
        state <= IDLE;
        fill <= 0;
        pos <= 0;
      end
      if (finished) begin
        head <= head + 1;
        if (m_axi_mem_BRESP != 0) fault <= 1;
      end
      if (reject) fault <= 1;
    end
  end
  wire signed [47 : 0] mx, my;
  wire v;
  reg busy, aw, w;
  reg [127 : 0] payload;
  reg [63 : 0] wa;
  assign met_valid = v && !busy;
  inference_core #(.WIDE(1))
      core(.clk(clk),
           .rst(rst),
           .vin(vin),
           .ready(ready),
           .last(np == 1),
           .tag(tag),
           .feature(item[101 : 0]),
           .px(item[121 : 102]),
           .py(item[141 : 122]),
           .row_valid(rv),
           .row_ready(row_ready),
           .ids(item[17 : 0]),
           .row_end(item[18]),
           .event_end(nr == 1),
           .graph_done(graph_done),
           .graph_bad(graph_bad),
           .reject(reject),
           .rejected(),
           .weight_valid(weight_valid),
           .weight(weight),
           .node(node),
           .out_tag(out_tag),
           .valid(v),
           .take(!busy),
           .mx(mx),
           .my(my),
           .trace_row(trace_row),
           .trace_dst(trace_dst),
           .trace_sources(trace_sources),
           .cuts(),
           .resumes(),
           .gate_free());
  assign m_axi_mem_AWADDR = wa;
  assign m_axi_mem_AWLEN = 0;
  assign m_axi_mem_AWSIZE = 6;
  assign m_axi_mem_AWBURST = 1;
  assign m_axi_mem_AWVALID = aw;
  assign m_axi_mem_WVALID = w;
  assign m_axi_mem_WDATA = {384'b0, payload};
  assign m_axi_mem_WSTRB = 64'hffff;
  assign m_axi_mem_WLAST = 1;
  assign m_axi_mem_BREADY = busy && !aw && !w;
  assign finished = m_axi_mem_BREADY && m_axi_mem_BVALID;
  assign finished_tag = payload[31 : 0];
  always @(posedge clk) begin
    if (rst) begin
      busy <= 0;
      aw <= 0;
      w <= 0;
    end else begin
      if (met_valid) begin
        busy <= 1;
        aw <= 1;
        w <= 1;
        wa <= dst[head[3 : 0]];
        payload <= {my, mx, out_tag};
      end
      if (aw && m_axi_mem_AWREADY) aw <= 0;
      if (w && m_axi_mem_WREADY) w <= 0;
      if (finished) busy <= 0;
    end
  end
endmodule
