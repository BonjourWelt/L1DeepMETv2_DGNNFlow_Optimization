// Resident Parallel FIP, eight columns per lane. WIDE splits projection
// into two disjoint eight-pair sums, applying the bias only once.
module dot
    #(parameter KIND = 0, WIDE = 1,
      parameter W = KIND == 1   ? 64
                    : KIND == 0 ? 32
                                : 16)
    (input clk, rst, start, layer,
     input [511 : 0] x,
     output reg done,
     output reg [W * 40 - 1 : 0] data);
  localparam SPLIT = KIND == 1 && WIDE, L = SPLIT ? 8 : 16, GROUPS = KIND == 0 && !WIDE ? 2 : 1;
  localparam C = W / GROUPS;
  reg [319 : 0] tablew[0 : 373];
  initial
    $readmemh("matrix.hex", tablew);
  reg [511 : 0] vec, original;
  reg run, grp, ly;
  reg [3 : 0] k;
  reg [6 : 0] valid, first, last, group_pipe;
  always @(posedge clk) begin
    if (rst) begin
      run <= 0;
      done <= 0;
      valid <= 0;
    end else begin
      done <= valid[6] && last[6] && group_pipe[6] == GROUPS - 1;
      valid <= {valid[5 : 0], run};
      first <= {first[5 : 0], k == 0};
      last <= {last[5 : 0], k == L - 1};
      group_pipe <= {group_pipe[5 : 0], grp};
      if (start) begin
        run <= 1;
        k <= 0;
        grp <= 0;
        ly <= layer;
      end else if (run) begin
        k <= k + 1;
        if (k == L - 1) begin
          if (grp == GROUPS - 1)
            run <= 0;
          else begin
            grp <= 1;
            k <= 0;
          end
        end
      end
    end
  end
  // Shift the payload independently of reset. Valid tokens alone control writes.
  always @(posedge clk) begin
    if (start) begin
      vec <= x;
      original <= x;
    end else if (GROUPS > 1 && run && k == L - 1 && !grp)
      vec <= original;
    else
      vec <= vec >> 32;
  end
  // One shared input product per half-vector. Register the broadcast
  // after the DSP output so placement may replicate the registers only.
  wire signed [31 : 0] correction[0 : SPLIT];
  for (genvar u = 0; u <= SPLIT; u = u + 1) begin : common
    reg signed [15 : 0] x0, x1;
    `ifdef MET_SYNTHESIS_HINTS
    (* use_dsp = "yes" *)
    `endif
    reg signed [31 : 0] xy, xy_p;
    `ifdef MET_SYNTHESIS_HINTS
    (* max_fanout = 10, shreg_extract = "no" *)
    `endif
    reg signed [31 : 0] xy_buf;
    always @(posedge clk) begin
      x0 <= vec[u * 256 +: 16];
      x1 <= vec[u * 256 + 16 +: 16];
      xy <= x0 * x1;
      xy_p <= xy;
      xy_buf <= xy_p;
    end
    assign correction[u] = xy_buf;
  end
  for (genvar j = 0; j < C; j = j + 1) begin : col
    wire signed [39 : 0] sum[0 : 1];
    for (genvar s = 0; s <= SPLIT; s = s + 1) begin : part
      localparam O = KIND == 0 ? 0 : KIND == 1 ? 68 : 340;
      localparam T = 40 * (j % 8);
      wire [8 : 0] off = O + (KIND == 1 && ly ? 136 : 0);
      wire [3 : 0] g = j / 8 + (GROUPS == 2 && grp ? 2 : 0);
      wire signed [15 : 0] a = vec[s * 256 +: 16], b = vec[s * 256 + 16 +: 16];
      wire [35 : 0] w = tablew[off + 16 * g + k + s * 8][T +: 36];
      reg signed [17 : 0] p, q;
      reg [35 : 0] coeff;
      `ifdef MET_SYNTHESIS_HINTS
      (* max_fanout = 12 *)
      `endif
      reg signed [15 : 0] ar, br;
      `ifdef MET_SYNTHESIS_HINTS
      (* use_dsp = "yes" *)
      `endif
      reg signed [35 : 0] mul;
      reg signed [35 : 0] mul_q;
      `ifdef MET_SYNTHESIS_HINTS
      (* use_dsp = "no" *)
      `endif
      reg signed [39 : 0] term, addend, acc;
      reg signed [39 : 0] bias[0 : 5];
      always @(posedge clk) begin
        ar <= a;
        br <= b;
        coeff <= w;
        p <= ar + $signed(coeff[35 : 18]);
        q <= br + $signed(coeff[17 : 0]);
        mul <= p * q;
        mul_q <= mul;
        term <= mul_q - $signed(correction[s]);
        addend <= term;
        bias[0] <= s == 0 ? tablew[off + W / 8 * 16 + g][T +: 40] : 0;
        for (integer i = 1; i < 6; i = i + 1) bias[i] <= bias[i - 1];
        acc <= (first[5] ? bias[5] : acc) + addend;
      end
      assign sum[s] = acc;
    end
    if (!SPLIT) assign sum[1] = 0;
    always @(posedge clk)
      if (GROUPS == 1 || (valid[6] && last[6])) begin
        if (GROUPS == 2 && group_pipe[6])
          data[(W - C + j) * 40 +: 40] <= sum[0] + sum[1];
        else
          data[j * 40 +: 40] <= sum[0] + sum[1];
      end
  end
endmodule

module activate
    #(parameter N = 16)
    (input clk, rst, start,
     input [N * 16 - 1 : 0] x,
     output reg done,
     output reg [N * 16 - 1 : 0] y);
  reg [15 : 0] lut[0 : 8191];
  initial
    $readmemh("elu.hex", lut);
  reg [N * 16 - 1 : 0] shift;
  reg [5 : 0] left;
  wire signed [15 : 0] a = shift[15 : 0];
  always @(posedge clk) begin
    if (rst) begin
      left <= 0;
      done <= 0;
    end else begin
      done <= left == 1;
      if (start) begin
        left <= N;
        shift <= x;
      end else if (left != 0) begin
        left <= left - 1;
        shift <= shift >> 16;
      end
      if (left != 0) begin
        y <= {a >= 0 ? a : a < -8192 ? 16'hfc00 : lut[a[12 : 0]], y[16 * N - 1 : 16]};
      end
    end
  end
endmodule

module encoder
    #(parameter WIDE = 1)
    (input clk, rst, start,
     input [101 : 0] x,
     output done,
     output [511 : 0] y);
  localparam L = WIDE ? 2 : 1;
  wire [L - 1 : 0] cv, bo;
  wire [255 : 0] cont[0 : L - 1];
  wire [511 : 0] normed[0 : L - 1];
  wire rv, av, dv, ev;
  wire [255 : 0] cat, act;
  reg [255 : 0] fifo[0 : 3];
  reg [1 : 0] wp, rp;
  reg ci, bi;
  reg [1 : 0] cat_valid;
  wire [1279 : 0] d;
  wire [511 : 0] scaled, pre;
  category_rom cat0(clk,
                    start,
                    x[98 : 96],
                    x[101 : 99],
                    rv,
                    cat);
  always @(posedge clk) begin
    if (rst) begin
      wp <= 0;
      rp <= 0;
      ci <= 0;
      bi <= 0;
      cat_valid <= 0;
    end else begin
      cat_valid <= {cat_valid[0], start};
      if (rv && cat_valid[1]) begin
        fifo[wp] <= cat;
        wp <= wp + 1;
      end
      if (av) rp <= rp + 1;
      if (start && WIDE) ci <= !ci;
      if (ev && WIDE) bi <= !bi;
    end
  end
  for (genvar j = 0; j < L; j = j + 1) begin : lane
    cont_engine cont0(clk,
                      rst,
                      start && ci == j,
                      ,
                      x[15 : 0],
                      x[31 : 16],
                      x[47 : 32],
                      x[63 : 48],
                      x[79 : 64],
                      x[95 : 80],
                      1'b1,
                      cv[j],
                      cont[j]);
    bn_serial norm(clk,
                   rst,
                   ev && bi == j,
                   ,
                   pre,
                   1'b1,
                   bo[j],
                   normed[j]);
  end
  activate a(clk,
             rst,
             |cv,
             cv[0] ? cont[0] : cont[L - 1],
             av,
             act);
  dot #(0,
        WIDE)
      enc(clk,
          rst,
          av,
          1'b0,
          {act, fifo[rp]},
          dv,
          d);
  for (genvar i = 0; i < 32; i = i + 1) assign scaled[16 * i +: 16] = d[i * 40 + 10 +: 16];
  if (WIDE) begin
    activate lo(clk,
                rst,
                dv,
                scaled[255 : 0],
                ev,
                pre[255 : 0]);
    activate hi(clk,
                rst,
                dv,
                scaled[511 : 256],
                ,
                pre[511 : 256]);
  end else begin
    activate #(32)
        b(clk,
          rst,
          dv,
          scaled,
          ev,
          pre);
  end
  assign done = |bo;
  assign y = bo[0] ? normed[0] : normed[L - 1];
endmodule

module head
    (input clk, rst, start,
     input [511 : 0] x,
     output reg done,
     output reg [15 : 0] weight);
  wire dv, av, ov;
  wire [639 : 0] d;
  wire [255 : 0] scaled, act;
  wire signed [15 : 0] logit;
  reg [15 : 0] lut[0 : 16383];
  initial
    $readmemh("sigmoid.hex", lut);
  dot #(2)
      hd(clk,
         rst,
         start,
         1'b0,
         x,
         dv,
         d);
  for (genvar i = 0; i < 16; i = i + 1) assign scaled[16 * i +: 16] = d[40 * i + 10 +: 16];
  activate a(clk,
             rst,
             dv,
             scaled,
             av,
             act);
  output2_engine o(clk,
                   rst,
                   av,
                   ,
                   act,
                   1'b1,
                   ov,
                   logit);
  always @(posedge clk) begin
    done <= !rst && ov;
    if (ov) weight <= logit < -8192 ? 15 : logit >= 8192 ? 1024 : lut[logit[13 : 0] ^ 14'h2000];
  end
endmodule
