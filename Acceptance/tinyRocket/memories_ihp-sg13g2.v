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
  wire [63:0] q;
  RM_IHPSG13_1P_64x64_c2_bm_bist macro (
    .A_CLK(RW0_clk), .A_MEN(RW0_en), .A_WEN(RW0_wmode), .A_REN(~RW0_wmode), .A_DLY(1'b1),
    .A_ADDR(RW0_addr), .A_DIN({32'b0, RW0_wdata}), .A_BM({32'b0, {8{RW0_wmask[3]}}, {8{RW0_wmask[2]}}, {8{RW0_wmask[1]}}, {8{RW0_wmask[0]}}}), .A_DOUT(q),
    .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0),
    .A_BIST_ADDR(6'b0), .A_BIST_DIN(64'b0), .A_BIST_BM(64'b0));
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
  wire [63:0] q;
  RM_IHPSG13_1P_64x64_c2_bm_bist macro (
    .A_CLK(RW0_clk), .A_MEN(RW0_en), .A_WEN(RW0_wmode), .A_REN(~RW0_wmode), .A_DLY(1'b1),
    .A_ADDR(RW0_addr), .A_DIN({32'b0, RW0_wdata}), .A_BM({32'b0, {32{RW0_wmask}}}), .A_DOUT(q),
    .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0),
    .A_BIST_ADDR(6'b0), .A_BIST_DIN(64'b0), .A_BIST_BM(64'b0));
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
  wire [63:0] q;
  RM_IHPSG13_1P_64x64_c2_bm_bist macro (
    .A_CLK(RW0_clk), .A_MEN(RW0_en), .A_WEN(RW0_wmode), .A_REN(~RW0_wmode), .A_DLY(1'b1),
    .A_ADDR({4'b0, RW0_addr}), .A_DIN({39'b0, RW0_wdata}), .A_BM({32'b0, {32{RW0_wmask}}}), .A_DOUT(q),
    .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0),
    .A_BIST_ADDR(6'b0), .A_BIST_DIN(64'b0), .A_BIST_BM(64'b0));
  assign RW0_rdata = q[24:0];
endmodule
