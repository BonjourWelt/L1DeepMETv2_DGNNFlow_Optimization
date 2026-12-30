// One node per clock. Eighteen registered one-bit steps give an 18-bit
// quotient for |x-mean|*1024 < 2^26 and the frozen roots >= 281.
module residual
    (input clk, rst, start, layer,
     input [511 : 0] data, h,
     output done,
     output [511 : 0] y);
  reg [15 : 0] w[0 : 5999];
  initial
    $readmemh("direct.hex", w);
  reg [21 : 0] v;
  // Layer remains stable from row scan to retirement. Local copies serve the lanes.
  `ifdef MET_SYNTHESIS_HINTS
  (* max_fanout = 32 *)
  `endif
  reg ly;
  always @(posedge clk)
    ly <= layer;
  always @(posedge clk)
    v <= rst ? 0 : {v[20 : 0], start};
  assign done = v[21];
  // The layer stays selected until all writes retire.
  for (genvar i = 0; i < 32; i = i + 1) begin : lane
    localparam A = 5744 + i;
    wire signed [16 : 0] diff = $signed(data[i * 16 +: 16]) - $signed(ly ? w[A + 128] : w[A]);
    wire [15 : 0] mag = diff < 0 ? -diff : diff;
    wire [10 : 0] den = ly ? w[A + 160] : w[A + 32];
    reg [28 : 0] work[0 : 18];
    reg [18 : 0] neg;
    reg [15 : 0] skip[0 : 20];
    always @(posedge clk) begin
      begin
        work[0] <= {3'b0, mag, 10'b0};
        skip[0] <= h[i * 16 +: 16];
      end
      neg <= {neg[17 : 0], diff[16]};
    end
    for (genvar d = 0; d < 20; d = d + 1) always @(posedge clk)
        skip[d + 1] <= skip[d];
    for (genvar t = 0; t < 18; t = t + 1) begin : stage
      wire [28 : 0] part[0 : 1];
      assign part[0] = work[t];
      for (genvar j = 0; j < 1; j = j + 1) begin : step
        wire [11 : 0] sub = part[j][28 : 17] - {1'b0, den};
        assign part[j + 1] = {sub[11] ? part[j][27 : 17] : sub[10 : 0], part[j][16 : 0], !sub[11]};
      end
      always @(posedge clk)
        work[t + 1] <= part[1];
    end
    reg signed [15 : 0] q;
    `ifdef MET_SYNTHESIS_HINTS
    (* use_dsp = "yes" *)
    `endif
    reg signed [31 : 0] mul;
    reg [15 : 0] r;
    always @(posedge clk) begin
      q <= neg[18] ? -work[18][15 : 0] : work[18][15 : 0];
      mul <= q * $signed(ly ? w[A + 192] : w[A + 64]);
      r <= skip[20] + mul[25 : 10] + (ly ? w[A + 224] : w[A + 96]);
    end
    assign y[i * 16 +: 16] = r;
  end
endmodule
