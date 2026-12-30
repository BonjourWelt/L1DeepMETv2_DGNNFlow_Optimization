module category_rom
    (input wire clk,
     input wire valid_in,
     input wire [2 : 0] charge,
     input wire [2 : 0] pdg,
     output reg valid_out,
     output reg [255 : 0] data_out);
  `ifdef MET_SYNTHESIS_HINTS
  (* rom_style = "distributed" *)
  `endif
  reg [255 : 0] rom[0 : 20];
  reg [4 : 0] address;
  reg legal;
  initial
    $readmemh("category_rom.memh", rom);
  always @(posedge clk) begin
    legal <= valid_in && (charge < 3) && (pdg < 7);
    address <= charge * 7 + pdg;
    valid_out <= legal;
    data_out <= legal ? rom[address] : 256'b0;
  end
endmodule
