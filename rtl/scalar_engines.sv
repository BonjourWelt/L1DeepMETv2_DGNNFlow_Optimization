module cont_engine
    (input wire clk, rst,
     input wire in_valid,
     output wire in_ready,
     input wire signed [15 : 0] x0, x1, x2, x3, x4, x5,
     input wire accept,
     output reg out_valid,
     output reg [255 : 0] out_data);
  reg signed [15 : 0] w[0 : 95], bias[0 : 15], x[0 : 5];
  initial begin
    $readmemh("cont_weights.memh", w);
    $readmemh("cont_bias.memh", bias);
  end
  reg [4 : 0] k;
  reg busy;
  wire ce = !out_valid || accept;
  assign in_ready = ce && !busy;
  reg [2 : 0] valid;
  reg [4 : 0] k0, k1, k2;
  always @(posedge clk) begin
    if (rst) begin
      k <= 0;
      busy <= 0;
      valid <= 0;
      out_valid <= 0;
    end else if (ce) begin
      valid <= {valid[1 : 0], busy};
      k0 <= k;
      k1 <= k0;
      k2 <= k1;
      out_valid <= valid[2] && k2 == 23;
      if (in_valid && !busy) begin
        {x[5], x[4], x[3], x[2], x[1], x[0]} <= {x5, x4, x3, x2, x1, x0};
        busy <= 1;
        k <= 0;
      end else if (busy) begin
        if (k == 23)
          busy <= 0;
        else
          k <= k + 1;
      end
    end
  end
  for (genvar i = 0; i < 4; i = i + 1) begin : lane
    reg signed [15 : 0] a, b, term, acc;
    `ifdef MET_SYNTHESIS_HINTS
    (* use_dsp = "yes" *)
    `endif
    reg signed [31 : 0] p;
    wire [15 : 0] added = acc + term;
    always @(posedge clk)
      if (ce) begin
        a <= x[k % 6];
        b <= w[(k / 6) * 24 + i * 6 + (k % 6)];
        p <= a * b;
        term <= p[25 : 10];
        if (valid[2]) begin
          case (k2)
            0, 6, 12, 18:
              acc <= bias[(k2 / 6) * 4 + i] + term;
            5:
              out_data[16 * i +: 16] <= added;
            11:
              out_data[64 + 16 * i +: 16] <= added;
            17:
              out_data[128 + 16 * i +: 16] <= added;
            23:
              out_data[192 + 16 * i +: 16] <= added;
            default:
              acc <= added;
          endcase
        end
      end
  end
endmodule

module output2_engine
    (input wire clk, rst,
     input wire in_valid,
     output wire in_ready,
     input wire [255 : 0] in_data,
     input wire accept,
     output reg out_valid,
     output reg signed [15 : 0] out_data);
  reg signed [15 : 0] w[0 : 15], bias[0 : 0];
  reg [255 : 0] x;
  initial begin
    $readmemh("output2_weights.memh", w);
    $readmemh("output2_bias.memh", bias);
  end
  reg [1 : 0] k;
  reg busy;
  wire ce = !out_valid || accept;
  assign in_ready = ce && !busy;
  reg [4 : 0] v, first, last;
  wire signed [21 : 0] t[0 : 3];
  for (genvar i = 0; i < 4; i = i + 1) begin : lane
    reg signed [15 : 0] a, b;
    `ifdef MET_SYNTHESIS_HINTS
    (* use_dsp = "yes" *)
    `endif
    reg signed [31 : 0] p;
    reg signed [21 : 0] d;
    always @(posedge clk)
      if (ce) begin
        a <= x[k * 64 + 16 * i +: 16];
        b <= w[k * 4 + i];
        p <= a * b;
        d <= p[31 : 10];
      end
    assign t[i] = d;
  end
  // Keep per-product truncation. Widen the sum of all 16 signed terms.
  reg signed [22 : 0] s0, s1;
  reg signed [23 : 0] s;
  reg signed [25 : 0] acc;
  wire signed [25 : 0] y = (first[4] ? bias[0] : acc) + s;
  always @(posedge clk) begin
    if (rst) begin
      busy <= 0;
      k <= 0;
      v <= 0;
      out_valid <= 0;
    end else if (ce) begin
      if (in_valid && !busy) begin
        busy <= 1;
        x <= in_data;
        k <= 0;
      end else if (busy) begin
        k <= k + 1;
        if (k == 3) busy <= 0;
      end
      v <= {v[3 : 0], busy};
      first <= {first[3 : 0], k == 0};
      last <= {last[3 : 0], k == 3};
      s0 <= t[0] + t[1];
      s1 <= t[2] + t[3];
      s <= s0 + s1;
      if (v[4]) acc <= y;
      out_valid <= v[4] && last[4];
      if (v[4] && last[4]) begin
        if (y > 26'sd32767)
          out_data <= 16'sh7fff;
        else if (y < -26'sd32768)
          out_data <= 16'sh8000;
        else
          out_data <= y[15 : 0];
      end
    end
  end
endmodule

// Exact truncation toward zero. For this weight image root>=64, so
// abs((x-mean)<<10) < root*2^20. One restoring bit per stage.
`ifdef MET_SYNTHESIS_HINTS
(* use_dsp = "no" *)
`endif
module bn_serial
    (input wire clk, rst,
     input wire in_valid,
     output wire in_ready,
     input wire [511 : 0] in_data,
     input wire accept,
     output reg out_valid,
     output reg [511 : 0] out_data);
  reg signed [15 : 0] mean[0 : 31], gamma[0 : 31], beta[0 : 31];
  reg [15 : 0] root[0 : 31];
  initial begin
    $readmemh("bn_mean.memh", mean);
    $readmemh("bn_gamma.memh", gamma);
    $readmemh("bn_beta.memh", beta);
    $readmemh("bn_root.memh", root);
  end
  reg [511 : 0] buf_x;
  reg [4 : 0] k;
  reg busy;
  wire ce = !out_valid || accept;
  assign in_ready = ce && (!busy || k == 31);
  reg signed [16 : 0] delta;
  reg [15 : 0] denom;
  reg [25 : 0] remq[0 : 20];
  reg [10 : 0] den[0 : 20];
  reg signq[0 : 20];
  reg [4 : 0] tag[0 : 25];
  reg [25 : 0] v;
  wire [16 : 0] mag = delta[16] ? -delta : delta;
  always @(posedge clk)
    if (ce) begin
      delta <= $signed(buf_x[15 : 0]) - mean[k];
      denom <= root[k];
      remq[0] <= {mag[15 : 0], 10'd0};
      den[0] <= denom[10 : 0];
      signq[0] <= delta[16];
    end
  // Frozen roots are 64..295. Keep remainder and dividend separate.
  reg [10 : 0] remn[0 : 20];
  always @(posedge clk)
    if (ce) remn[0] <= {5'b0, mag[15 : 10]};
  for (genvar j = 0; j < 20; j = j + 1) begin : div
    wire [11 : 0] sub = {remn[j], remq[j][19]} - {1'b0, den[j]};
    always @(posedge clk)
      if (ce) begin
        den[j + 1] <= den[j];
        signq[j + 1] <= signq[j];
        remq[j + 1] <= {6'd0, remq[j][18 : 0], !sub[11]};
        remn[j + 1] <= sub[11] ? {remn[j][9 : 0], remq[j][19]} : sub[10 : 0];
      end
  end
  reg signed [15 : 0] q;
  reg signed [7 : 0] dg;
  reg signed [27 : 0] coarse, prod;
  reg signed [18 : 0] q1;
  reg [15 : 0] result;
  integer i;
  always @(posedge clk) begin
    if (rst) begin
      busy <= 0;
      out_valid <= 0;
      v <= 0;
      k <= 0;
    end else if (ce) begin
      if (in_valid && in_ready) begin
        buf_x <= in_data;
        k <= 0;
        busy <= 1;
      end else if (busy) begin
        buf_x <= buf_x >> 16;
        k <= k + 1;
        if (k == 31) busy <= 0;
      end
      v <= {v[24 : 0], busy};
      tag[0] <= k;
      for (i = 1; i < 26; i = i + 1) tag[i] <= tag[i - 1];
      q <= signq[20] ? -$signed({1'b0, remq[20][19 : 0]}) : $signed({1'b0, remq[20][19 : 0]});
      dg <= gamma[tag[21]] - 1024;
      coarse <= q * dg;
      q1 <= q;
      prod <= coarse + (q1 <<< 10);
      result <= (prod >>> 10) + beta[tag[24]];
      if (v[25]) out_data[tag[25] * 16 +: 16] <= result;
      out_valid <= v[25] && tag[25] == 31;
    end
  end
endmodule
