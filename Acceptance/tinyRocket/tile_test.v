// Runs a program on RocketTile with the memory wrappers and the macro models behind them.
// A TileLink memory holds the program and receives the reports. Written for this package.
`timescale 1ns/10ps
module tile_test;
  reg clock = 0, reset = 1;
  always #10 clock = ~clock;
  wire a_valid, d_ready;
  wire [2:0] a_opcode;
  wire [3:0] a_size, a_mask;
  wire a_source;
  wire [31:0] a_address, a_data;
  reg busy = 0;
  reg [2:0] opcode = 0;
  reg [3:0] size = 0;
  reg source = 0;
  reg [31:0] address = 32'h60000000;
  integer beats = 0, cycle = 0, fetches = 0;
  reg [31:0] rom [0:4095], stack [0:16383];
  wire [31:0] data = address[31:28] == 4'h6 ? stack[address[15:2]] : rom[address[13:2]];
  RocketTile tile (
    .clock(clock), .reset(reset),
    .auto_intsink_in_sync_0(1'b0), .auto_int_in_xing_in_1_sync_0(1'b0), .auto_int_in_xing_in_0_sync_0(1'b0), .auto_int_in_xing_in_0_sync_1(1'b0),
    .auto_tl_slave_xing_in_a_valid(1'b0), .auto_tl_slave_xing_in_a_bits_opcode(3'b0), .auto_tl_slave_xing_in_a_bits_param(3'b0),
    .auto_tl_slave_xing_in_a_bits_size(3'b0), .auto_tl_slave_xing_in_a_bits_source(5'b0), .auto_tl_slave_xing_in_a_bits_address(32'b0),
    .auto_tl_slave_xing_in_a_bits_mask(4'b0), .auto_tl_slave_xing_in_a_bits_data(32'b0), .auto_tl_slave_xing_in_d_ready(1'b1),
    .auto_tl_master_xing_out_a_ready(!busy), .auto_tl_master_xing_out_a_valid(a_valid), .auto_tl_master_xing_out_a_bits_opcode(a_opcode),
    .auto_tl_master_xing_out_a_bits_size(a_size), .auto_tl_master_xing_out_a_bits_source(a_source), .auto_tl_master_xing_out_a_bits_address(a_address),
    .auto_tl_master_xing_out_a_bits_mask(a_mask), .auto_tl_master_xing_out_a_bits_data(a_data),
    .auto_tl_master_xing_out_d_ready(d_ready), .auto_tl_master_xing_out_d_valid(busy), .auto_tl_master_xing_out_d_bits_opcode(opcode == 4 ? 3'd1 : 3'd0),
    .auto_tl_master_xing_out_d_bits_param(2'b0), .auto_tl_master_xing_out_d_bits_size(size), .auto_tl_master_xing_out_d_bits_source(source),
    .auto_tl_master_xing_out_d_bits_sink(1'b0), .auto_tl_master_xing_out_d_bits_denied(1'b0), .auto_tl_master_xing_out_d_bits_data(data),
    .auto_tl_master_xing_out_d_bits_corrupt(1'b0));
  integer lane, index, entry, seed = 1;
  // Contents and outputs after power up are unknown but definite, so they get random values.
`ifdef SKY130
  `define CONTENTS macro.mem
  `define OUTPUT macro.dout0
`else
  `define CONTENTS macro.i_SRAM_1P_behavioral_bm_bist.memory
  `define OUTPUT macro.i_SRAM_1P_behavioral_bm_bist.dr_r
`endif
  initial begin
    if ($value$plusargs("seed=%d", seed)) $display("seed %0d", seed);
    #1;
    tile.dcache.data.data_arrays_0.data_arrays_0_ext.`OUTPUT = $random(seed);
    tile.frontend.icache.data_arrays_0.data_arrays_0_0_ext.`OUTPUT = $random(seed);
    tile.frontend.icache.tag_array.tag_array_ext.`OUTPUT = $random(seed);
    for (entry = 0; entry < 64; entry = entry + 1) begin
      tile.dcache.data.data_arrays_0.data_arrays_0_ext.`CONTENTS[entry] = {$random(seed), $random(seed)};
      tile.frontend.icache.data_arrays_0.data_arrays_0_0_ext.`CONTENTS[entry] = {$random(seed), $random(seed)};
      tile.frontend.icache.tag_array.tag_array_ext.`CONTENTS[entry] = {$random(seed), $random(seed)};
    end
  end
  initial begin
    for (index = 0; index < 4096; index = index + 1) rom[index] = 0;
    for (index = 0; index < 16384; index = index + 1) stack[index] = 0;
    $readmemh("program.hex", rom);
    #205 reset = 0;
  end
  always @(posedge clock) if (!reset) begin
    cycle <= cycle + 1;
    if (cycle == 0) $display("start");
    if (busy && d_ready) begin
      if (beats == 1) busy <= 0;
      beats <= beats - 1; address <= address + 4;
    end
    if (!busy && a_valid) begin
      if (^{a_opcode, a_size, a_address} === 1'bx) begin $display("unknown request"); $finish; end
      if (a_opcode != 4 && a_size > 2) begin $display("unsupported burst"); $finish; end
      busy <= 1; opcode <= a_opcode; size <= a_size; source <= a_source; address <= a_address;
      beats <= a_opcode == 4 && a_size > 2 ? 1 << (a_size - 2) : 1;
      if (a_opcode == 4 && a_size == 6) fetches <= fetches + 1;
      if (a_opcode != 4) begin
        for (lane = 0; lane < 4; lane = lane + 1) if (a_mask[lane]) stack[a_address[15:2]][8*lane +: 8] <= a_data[8*lane +: 8];
        if (a_address >= 32'h60000000 && a_address < 32'h60000400) begin
          if (a_address == 32'h600003fc) begin $display("cycles %0d refills %0d", cycle, fetches); $finish; end
          $display("report %0d %h", a_address[9:2], a_data);
        end
      end
    end
    if (cycle == 400000) begin $display("timeout"); $finish; end
  end
endmodule
