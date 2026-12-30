// Independent inference core. The host streams particles first, then
// packed inbound adjacency rows. No eta-phi search is instantiated here.
module inference_core
    #(parameter WIDE = 1)
    (input clk, rst, vin, last,
     input [101 : 0] feature,
     input signed [19 : 0] px, py,
     input [31 : 0] tag,
     output ready,
     output reg reject,
     output reg [31 : 0] rejected,
     input row_valid, row_end, event_end,
     input [17 : 0] ids,
     output row_ready,
     output graph_done, graph_bad,
     output weight_valid,
     output [15 : 0] weight,
     output [8 : 0] node,
     output [31 : 0] out_tag,
     output reg valid,
     input take,
     output reg signed [47 : 0] mx, my,
     output reg [31 : 0] cuts, resumes,
     output gate_free,
     output trace_row,
     output [8 : 0] trace_dst,
     output [17 : 0] trace_sources);
  localparam D = WIDE ? 3 : 2, A = WIDE ? 5 : 3, P = WIDE ? 7 : 4, R = 256;
  function [7 : 0] inc
      (input [7 : 0] a);
    inc = a + 1;
  endfunction
  reg [7 : 0] put, enc, job, ret, release0;
  reg [2 : 0] job_A;
  reg [2 : 0] job_P;
  reg [1 : 0] job_D;
  reg [2 : 0] ret_P;
  reg [1 : 0] ret_D;
  reg [2 : 0] enc_P;
  reg [1 : 0] enc_D;
  reg [2 : 0] pn_P;
  reg [1 : 0] pn_D;
  reg [2 : 0] put_A;
  reg [2 : 0] put_P;
  reg [1 : 0] put_D;
  reg [8 : 0] size[0 : P - 1];
  reg [10 : 0] spans[0 : P - 1];
  reg [31 : 0] tags[0 : P - 1];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "block" *)
  `endif
  reg [101 : 0] raw[0 : D * 512 - 1];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "block", cascade_height = 2 *)
  `endif
  reg [39 : 0] momentum[0 : 4095];
  reg mom_we;
  reg [11 : 0] mom_addr;
  reg [39 : 0] mom_data;
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "ultra" *)
  `endif
  reg [511 : 0] h0[0 : D * 512 - 1];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "ultra" *)
  `endif
  reg [511 : 0] h0res[0 : D * 512 - 1];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "block" *)
  `endif
  reg [511 : 0] h1[0 : 511];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "ultra" *)
  `endif
  reg [511 : 0] h2[0 : D * 512 - 1];
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "block", cascade_height = 2 *)
  `endif
  reg [18 : 0] adj[0 : A * 2048 - 1];
  reg [8 : 0] count, rows;
  reg [10 : 0] writes;
  reg [11 : 0] edges;
  reg closing, bad;
  wire [7 : 0] flight = put - ret;
  wire [7 : 0] alive = put - release0;
  wire [7 : 0] raw_used = put - enc;
  wire [7 : 0] edge_used = put - job;
  wire [7 : 0] h0_used = enc - release0;
  wire [7 : 0] h2_used = job - ret;
  assign gate_free = !rst && !closing && raw_used < D;
  assign ready = gate_free && edge_used < A && flight < P &&
                 (count != 0 || (WIDE ? enc == put : alive < 2));
  wire fire = vin && ready;
  assign row_ready = closing && !rst;
  wire wr = row_ready && row_valid;
  wire [1 : 0] keep, invalid;
  for (genvar j = 0; j < 2; j = j + 1) begin : bounds
    assign keep[j] = ids[j * 9 +: 9] != 511;
    assign invalid[j] = keep[j] && ids[j * 9 +: 9] >= count;
  end
  wire [12 : 0] nedge = edges + keep[0] + keep[1];
  wire row_error =
           |invalid || (!row_end && keep != 3) || nedge > 3000 || rows >= count || writes >= 1900;
  assign graph_done = wr && event_end;
  assign graph_bad = bad || row_error || !row_end || rows + 1 != count;
  always @(posedge clk) begin
    if (fire && count < 400) begin
      raw[(put_D) * 512 + count] <= feature;
    end
    if (wr && !bad && writes < 1900) adj[(put_A) * 2048 + writes] <= {row_end, ids};
    reject <= 0;
    if (rst) begin
      put <= 0;
      count <= 0;
      closing <= 0;
      rows <= 0;
      writes <= 0;
      edges <= 0;
      bad <= 0;
    end else begin
      if (fire) begin
        if (count == 0) tags[put_P] <= tag;
        if (count < 400)
          count <= count + 1;
        else
          bad <= 1;
        if (last) closing <= 1;
      end
      if (wr && !bad) begin
        writes <= writes + 1;
        edges <= nedge[11 : 0];
        bad <= row_error;
        if (row_end) rows <= rows + 1;
      end
      if (graph_done) begin
        closing <= 0;
        count <= 0;
        rows <= 0;
        writes <= 0;
        edges <= 0;
        bad <= 0;
        if (graph_bad) begin
          reject <= 1;
          rejected <= tags[put_P];
        end else begin
          size[put_P] <= count;
          spans[put_P] <= writes + 1;
          put <= inc(put);
        end
      end
    end
  end

  // Stream as soon as the first particle is stored. A speculative H0
  // cannot be read until its graph is accepted. Flush only its own pipe.
  reg [8 : 0] ei, issue;
  reg [5 : 0] cool;
  wire ed;
  wire [511 : 0] ey;
  wire speculative = enc == put;
  // WIDE accepts a graph only while enc==put. After rejection count is zero
  // until the next first beat. Flush here, before that beat can be issued.
  wire abort_enc = reject;
  wire [8 : 0] available = speculative ? count : size[enc_P];
  wire estart = !abort_enc && h0_used < D && issue < available && cool == 0;
  reg [101 : 0] rawq;
  reg ev;
  always @(posedge clk) begin
    ev <= !rst && !abort_enc && estart;
    if (estart) rawq <= raw[(enc_D) * 512 + issue];
  end
  encoder #(WIDE)
      e(clk,
        rst || abort_enc,
        ev,
        rawq,
        ed,
        ey);
  wire accepted = !speculative;
  wire finish_enc = accepted && ei + {8'd0, ed} == available;
  always @(posedge clk) begin
    if (rst) begin
      enc <= 0;
      ei <= 0;
      issue <= 0;
      cool <= 0;
    end else if (abort_enc) begin
      ei <= 0;
      issue <= 0;
      cool <= 0;
    end else begin
      if (estart) begin
        cool <= WIDE ? 15 : 31;
        issue <= issue + 1;
      end else if (cool != 0)
        cool <= cool - 1;
      if (ed) begin
        h0[(enc_D) * 512 + ei] <= ey;
        h0res[(enc_D) * 512 + ei] <= ey;
        ei <= ei + 1;
      end
      if (finish_enc) begin
        enc <= inc(enc);
        ei <= 0;
        issue <= 0;
      end
    end
  end

  // One PFIP array. Separate issue from writeback. Only drain at an
  // event/layer boundary, or a 128-cycle prefetch boundary with the second projection due.
  localparam Q = WIDE ? 8 : 16;
  reg [7 : 0] pn;
  reg [8 : 0] pi, pj, wi, wj;
  reg [1 : 0] phase;
  reg [4 : 0] gap;
  reg paused;
  wire pd;
  wire [2559 : 0] result;
  wire next1 = pn == inc(job);
  wire prefetch = WIDE && phase == 1 && next1;
  wire finish_block = WIDE && phase == 2 && next1 && pi[3 : 0] != 0;
  wire want2 = phase == 2 && !finish_block && wi == pi && h2_used < D;
  wire can1 = pn != enc && (pn == job || (next1 && phase == 3) || prefetch || finish_block);
  wire launch = gap == 0 && (want2 ? pj < size[job_P] : can1 && pi < size[pn_P]);
  reg [511 : 0] h0q, h1q;
  reg pv, sel, pvq;
  reg [511 : 0] pin;
  wire [8 : 0] res_read;
  always @(posedge clk) begin
    pv <= !rst && launch;
    sel <= want2;
    pvq <= !rst && pv;
    pin <= sel ? h1q : h0q;
    h0q <= h0[(pn_D) * 512 + pi];
    h1q <= h1[phase == 3 ? res_read : pj];
  end
  dot #(1,
        WIDE)
      proj(clk,
           rst,
           pvq,
           pl,
           pin,
           pd,
           result);
  `ifdef MET_SYNTHESIS_HINTS
  (* ram_style = "block" *)
  `endif
  reg [1279 : 0] center[0 : 1023];
  wire pl = pj != 0;
  wire [9 : 0] wa = pl ? {job[0], wj} : {pn[0], wi};
  wire p2end = pd && pl && wj + 1 == size[job_P];
  always @(posedge clk) begin
    if (rst) begin
      pn <= 0;
      pi <= 0;
      pj <= 0;
      wi <= 0;
      wj <= 0;
      gap <= 0;
      paused <= 0;
      cuts <= 0;
      resumes <= 0;
    end else begin
      if (gap != 0) gap <= gap - 1;
      if (launch) begin
        gap <= Q - 1;
        if (want2) begin
          pj <= pj + 1;
          if (pj == 0 && pi != 0) begin
            cuts <= cuts + 1;
            paused <= 1;
          end
        end else begin
          pi <= pi + 1;
          if (paused) begin
            resumes <= resumes + 1;
            paused <= 0;
          end
        end
      end
      if (pd) begin
        center[wa] <= result[1279 : 0];
        if (pl) begin
          if (p2end) begin
            pj <= 0;
            wj <= 0;
          end else
            wj <= wj + 1;
        end else if (wi + 1 == size[pn_P]) begin
          wi <= 0;
          pi <= 0;
          pn <= inc(pn);
        end else
          wi <= wi + 1;
      end
    end
  end

  // Linear scan of prepacked rows. Each lane owns one synchronous
  // neighbor RAM; all copies are filled from the same projection port.
  reg [8 : 0] mi, retired;
  reg [10 : 0] scan;
  reg row_fire;
  reg [18 : 0] row, adj_q;
  reg adj_v;
  wire layer = phase == 3;
  wire read_row = (phase == 1 || layer) && scan < spans[job_P];
  wire [17 : 0] sources = row[17 : 0];
  assign trace_row = row_fire;
  assign trace_dst = mi;
  assign trace_sources = sources;
  reg first_word;
  reg [3 : 0] live, last_token, first_token, isolated;
  reg last_valid;
  reg [511 : 0] skip_q;
  reg [1279 : 0] center_q;
  reg iso_q;
  reg [8 : 0] index[0 : 3];
  reg [895 : 0] fetched[0 : 1], near_q[0 : 1];
  reg [1279 : 0] central;
  wire [895 : 0] compact;
  for (genvar c = 0; c < 32; c = c + 1) assign compact[28 * c +: 28] = result[1280 + 40 * c +: 28];
  reg [511 : 0] skip0;
  assign res_read = index[2];
  reg [1 : 0] mask, mask_q;
  for (genvar j = 0; j < 2; j = j + 1) begin : gather
    `ifdef MET_SYNTHESIS_HINTS
    (* ram_style = "ultra" *)
    `endif
    reg [895 : 0] nb[0 : 1023];
    wire [8 : 0] id = sources[j * 9 +: 9];
    always @(posedge clk) begin
      if (pd) nb[wa] <= compact;
      if (row_fire) near_q[j] <= nb[{job[0], id}];
      fetched[j] <= near_q[j];
      mask_q[j] <= id == 511;
      mask[j] <= mask_q[j];
    end
  end
  always @(posedge clk) begin
    adj_q <= adj[{job_A, scan}];
    row <= adj_q;
    if (live[2]) begin
      central <= center[{job[0], index[2]}];
      skip0 <= h0res[(job_D) * 512 + index[2]];
    end
  end
  function automatic
    signed [39 : 0] greater(input signed [39 : 0] a, b);
    greater = a > b ? a : b;
  endfunction
  wire [511 : 0] z, myh;
  reg [511 : 0] zin, skip;
  reg bstart;
  wire md;
  for (genvar c = 0; c < 32; c = c + 1) begin : reduce
    reg signed [39 : 0] quad_max, bundle, best;
    wire signed [39 : 0] item[0 : 1];
    for (genvar j = 0; j < 2; j = j + 1)
      assign item[j] = mask[j] ? 40'h8000000000
                               : {{12{fetched[j][c * 28 + 27]}}, fetched[j][c * 28 +: 28]};
    wire signed [39 : 0] reduced = first_token[3] ? bundle : greater(best, bundle);
    always @(posedge clk) begin
      quad_max <= greater(item[0], item[1]);
      bundle <= quad_max;
      if (live[3]) best <= reduced;
    end
    wire signed [39 : 0] msg = $signed(center_q[40 * c +: 40]) + best;
    assign z[c * 16 +: 16] = iso_q ? 0 : msg[25 : 10];
  end
  residual bn(clk,
              rst,
              bstart,
              layer,
              zin,
              skip,
              md,
              myh);
  always @(posedge clk) begin
    last_valid <= !rst && live[3] && last_token[3];
    center_q <= central;
    iso_q <= isolated[3];
    skip_q <= layer ? h1q : skip0;
    bstart <= !rst && last_valid;
    zin <= z;
    skip <= skip_q;
    if (rst) begin
      job <= 0;
      phase <= 0;
      mi <= 0;
      retired <= 0;
      scan <= 0;
      row_fire <= 0;
      adj_v <= 0;
      live <= 0;
      release0 <= 0;
      first_word <= 1;
    end else begin
      adj_v <= read_row;
      row_fire <= adj_v;
      if (read_row) scan <= scan + 1;
      live <= {live[2 : 0], row_fire};
      last_token <= {last_token[2 : 0], row[18]};
      first_token <= {first_token[2 : 0], first_word};
      isolated <= {isolated[2 : 0], sources[8 : 0] == 511 && first_word};
      index[0] <= mi;
      index[1] <= index[0];
      index[2] <= index[1];
      index[3] <= index[2];
      if (phase == 0 && pn != job) phase <= 1;
      if (phase == 2 && p2end) phase <= 3;
      if (row_fire) begin
        first_word <= row[18];
        if (row[18]) mi <= mi + 1;
      end
      if (md) begin
        if (layer)
          h2[(job_D) * 512 + retired] <= myh;
        else
          h1[retired] <= myh;
        if (retired + 1 == size[job_P]) begin
          mi <= 0;
          retired <= 0;
          scan <= 0;
          if (layer) begin
            job <= inc(job);
            phase <= 0;
          end else begin
            release0 <= inc(job);
            phase <= 2;
          end
        end else
          retired <= retired + 1;
      end
    end
  end

  reg [8 : 0] sent;
  reg [4 : 0] hc;
  reg [8 : 0] hi;
  reg [8 : 0] head_count;
  always @(posedge clk)
    head_count <= size[ret_P];
  wire hs = !valid && ret != job && sent < size[ret_P] && hc == 0;
  reg hv, hvq;
  reg [511 : 0] hd_in;
  reg [511 : 0] h2q;
  reg [39 : 0] mom;
  always @(posedge clk) begin
    hv <= !rst && hs;
    hvq <= !rst && hv;
    hd_in <= h2q;
    h2q <= h2[(ret_D) * 512 + sent];
  end
  // Use simple dual-port RAM. The weight arrives many cycles after hi changes.
  reg [39 : 0] mom_q;
  always @(posedge clk) begin
    mom_addr <= {put_P, count};
    mom_data <= {px, py};
    mom_we <= fire && count < 400;
    if (mom_we) momentum[mom_addr] <= mom_data;
    mom_q <= momentum[{ret_P, hi}];
    mom <= mom_q;
  end
  head hd(clk,
          rst,
          hvq,
          hd_in,
          weight_valid,
          weight);
  assign node = hi;
  assign out_tag = tags[ret_P];
  wire signed [19 : 0] ax, ay;
  assign {ax, ay} = mom;
  `ifdef MET_SYNTHESIS_HINTS
  (* use_dsp = "yes" *)
  `endif
  reg signed [31 : 0] tx, ty;
  reg accum;
  reg signed [47 : 0] sx, sy;
  always @(posedge clk) begin
    if (rst) begin
      ret <= 0;
      valid <= 0;
      sent <= 0;
      hc <= 0;
      hi <= 0;
      sx <= 0;
      sy <= 0;
      accum <= 0;
    end else begin
      if (hs) begin
        sent <= sent + 1;
        hc <= 15;
      end else if (hc != 0)
        hc <= hc - 1;
      accum <= weight_valid;
      if (weight_valid) begin
        tx <= ax * $signed({1'b0, weight[10 : 0]});
        ty <= ay * $signed({1'b0, weight[10 : 0]});
      end
      if (accum) begin

        if (hi + 1 == head_count) begin
          valid <= 1;
          mx <= sx - tx;
          my <= sy - ty;
          hi <= 0;
          sx <= 0;
          sy <= 0;
        end else begin
          hi <= hi + 1;
          sx <= sx - tx;
          sy <= sy - ty;
        end
      end
      if (valid && take) begin
        ret <= inc(ret);
        sent <= 0;
        valid <= 0;
      end
    end
  end
  always @(posedge clk)
    if (rst)
      job_A <= 0;
    else if (md && layer && retired + 1 == size[job_P])
      job_A <= (job_A == A - 1) ? 0 : job_A + 1;
  always @(posedge clk)
    if (rst)
      job_P <= 0;
    else if (md && layer && retired + 1 == size[job_P])
      job_P <= (job_P == P - 1) ? 0 : job_P + 1;
  always @(posedge clk)
    if (rst)
      job_D <= 0;
    else if (md && layer && retired + 1 == size[job_P])
      job_D <= (job_D == D - 1) ? 0 : job_D + 1;
  always @(posedge clk)
    if (rst)
      ret_P <= 0;
    else if (valid && take)
      ret_P <= (ret_P == P - 1) ? 0 : ret_P + 1;
  always @(posedge clk)
    if (rst)
      ret_D <= 0;
    else if (valid && take)
      ret_D <= (ret_D == D - 1) ? 0 : ret_D + 1;
  always @(posedge clk)
    if (rst)
      enc_P <= 0;
    else if (finish_enc)
      enc_P <= (enc_P == P - 1) ? 0 : enc_P + 1;
  always @(posedge clk)
    if (rst)
      enc_D <= 0;
    else if (finish_enc)
      enc_D <= (enc_D == D - 1) ? 0 : enc_D + 1;
  always @(posedge clk)
    if (rst)
      pn_P <= 0;
    else if (pd && !pl && wi + 1 == size[pn_P])
      pn_P <= (pn_P == P - 1) ? 0 : pn_P + 1;
  always @(posedge clk)
    if (rst)
      pn_D <= 0;
    else if (pd && !pl && wi + 1 == size[pn_P])
      pn_D <= (pn_D == D - 1) ? 0 : pn_D + 1;
  always @(posedge clk)
    if (rst)
      put_A <= 0;
    else if (graph_done && !graph_bad)
      put_A <= (put_A == A - 1) ? 0 : put_A + 1;
  always @(posedge clk)
    if (rst)
      put_P <= 0;
    else if (graph_done && !graph_bad)
      put_P <= (put_P == P - 1) ? 0 : put_P + 1;
  always @(posedge clk)
    if (rst)
      put_D <= 0;
    else if (graph_done && !graph_bad)
      put_D <= (put_D == D - 1) ? 0 : put_D + 1;
endmodule
