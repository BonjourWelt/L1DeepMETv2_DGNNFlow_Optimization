module fixture
    (input clk,
     input [660 : 0] stimulus,
     output [859 : 0] observation);
  (* DONT_TOUCH = "TRUE" *) reg [660 : 0] launch;
  (* DONT_TOUCH = "TRUE" *) reg [859 : 0] capture;
  wire [859 : 0] observed;
  assign observation = capture;
  always @(posedge clk) begin
    launch <= stimulus;
    capture <= observed;
  end
  projection_axi dut(.clk(clk),
                     .rst(launch[0 +: 1]),
                     .cmd_valid(launch[1 +: 1]),
                     .cmd_ready(observed[0 +: 1]),
                     .cmd_src(launch[2 +: 64]),
                     .cmd_dst(launch[66 +: 64]),
                     .cmd_beats(launch[130 +: 9]),
                     .fault(observed[1 +: 1]),
                     .finished(observed[2 +: 1]),
                     .finished_tag(observed[3 +: 32]),
                     .m_axi_mem_ARADDR(observed[35 +: 64]),
                     .m_axi_mem_ARLEN(observed[99 +: 8]),
                     .m_axi_mem_ARSIZE(observed[107 +: 3]),
                     .m_axi_mem_ARBURST(observed[110 +: 2]),
                     .m_axi_mem_ARVALID(observed[112 +: 1]),
                     .m_axi_mem_ARREADY(launch[139 +: 1]),
                     .m_axi_mem_RDATA(launch[140 +: 512]),
                     .m_axi_mem_RRESP(launch[652 +: 2]),
                     .m_axi_mem_RLAST(launch[654 +: 1]),
                     .m_axi_mem_RVALID(launch[655 +: 1]),
                     .m_axi_mem_RREADY(observed[113 +: 1]),
                     .m_axi_mem_AWADDR(observed[114 +: 64]),
                     .m_axi_mem_AWLEN(observed[178 +: 8]),
                     .m_axi_mem_AWSIZE(observed[186 +: 3]),
                     .m_axi_mem_AWBURST(observed[189 +: 2]),
                     .m_axi_mem_AWVALID(observed[191 +: 1]),
                     .m_axi_mem_AWREADY(launch[656 +: 1]),
                     .m_axi_mem_WDATA(observed[192 +: 512]),
                     .m_axi_mem_WSTRB(observed[704 +: 64]),
                     .m_axi_mem_WLAST(observed[768 +: 1]),
                     .m_axi_mem_WVALID(observed[769 +: 1]),
                     .m_axi_mem_WREADY(launch[657 +: 1]),
                     .m_axi_mem_BVALID(launch[658 +: 1]),
                     .m_axi_mem_BRESP(launch[659 +: 2]),
                     .m_axi_mem_BREADY(observed[770 +: 1]),
                     .weight_valid(observed[771 +: 1]),
                     .weight(observed[772 +: 16]),
                     .node(observed[788 +: 9]),
                     .out_tag(observed[797 +: 32]),
                     .trace_row(observed[829 +: 1]),
                     .trace_dst(observed[830 +: 9]),
                     .trace_sources(observed[839 +: 18]),
                     .first_particle(observed[857 +: 1]),
                     .graph_done(observed[858 +: 1]),
                     .met_valid(observed[859 +: 1]));
endmodule
