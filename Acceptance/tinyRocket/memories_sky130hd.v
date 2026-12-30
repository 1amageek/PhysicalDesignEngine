// Memory wrappers of RocketTile for one process. Written for this package.
module data_arrays_0_ext(
  input  [5:0] RW0_addr,
  input  RW0_en,
  input  RW0_clk,
  input  RW0_wmode,
  input  [31:0] RW0_wdata,
  output [31:0] RW0_rdata,
  input  [3:0] RW0_wmask
);
  wire [31:0] q;
  sky130_sram_1kbyte_1rw1r_32x256_8 macro (
    .clk0(RW0_clk), .csb0(~RW0_en), .web0(~RW0_wmode), .wmask0(RW0_wmask),
    .addr0({2'b0, RW0_addr}), .din0(RW0_wdata), .dout0(q),
    .clk1(1'b0), .csb1(1'b1), .addr1(8'b0), .dout1());
  assign RW0_rdata = q[31:0];
endmodule
module data_arrays_0_0_ext(
  input  [5:0] RW0_addr,
  input  RW0_en,
  input  RW0_clk,
  input  RW0_wmode,
  input  [31:0] RW0_wdata,
  output [31:0] RW0_rdata,
  input  RW0_wmask
);
  wire [31:0] q;
  sky130_sram_1kbyte_1rw1r_32x256_8 macro (
    .clk0(RW0_clk), .csb0(~RW0_en), .web0(~RW0_wmode), .wmask0({4{RW0_wmask}}),
    .addr0({2'b0, RW0_addr}), .din0(RW0_wdata), .dout0(q),
    .clk1(1'b0), .csb1(1'b1), .addr1(8'b0), .dout1());
  assign RW0_rdata = q[31:0];
endmodule
module tag_array_ext(
  input  [1:0] RW0_addr,
  input  RW0_en,
  input  RW0_clk,
  input  RW0_wmode,
  input  [24:0] RW0_wdata,
  output [24:0] RW0_rdata,
  input  RW0_wmask
);
  wire [31:0] q;
  sky130_sram_1kbyte_1rw1r_32x256_8 macro (
    .clk0(RW0_clk), .csb0(~RW0_en), .web0(~RW0_wmode), .wmask0({4{RW0_wmask}}),
    .addr0({6'b0, RW0_addr}), .din0({7'b0, RW0_wdata}), .dout0(q),
    .clk1(1'b0), .csb1(1'b1), .addr1(8'b0), .dout1());
  assign RW0_rdata = q[24:0];
endmodule
