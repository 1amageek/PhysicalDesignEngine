// Compares the memory wrappers with the memory that the RTL of RocketTile expects:
// a masked write, and read data that is valid in the cycle after a read. The macro models
// of the processes run behind the wrappers. Written for this package.
`timescale 1ns/10ps
module memories_test;
  reg clk = 0, en = 0, wmode = 0;
  reg [5:0] addr = 0;
  reg [31:0] wdata = 0;
  reg [3:0] mask = 0;
  wire [31:0] word, plain;
  wire [24:0] tag;
  data_arrays_0_ext bytes (.RW0_addr(addr), .RW0_en(en), .RW0_clk(clk), .RW0_wmode(wmode), .RW0_wdata(wdata), .RW0_rdata(word), .RW0_wmask(mask));
  data_arrays_0_0_ext words (.RW0_addr(addr), .RW0_en(en), .RW0_clk(clk), .RW0_wmode(wmode), .RW0_wdata(wdata), .RW0_rdata(plain), .RW0_wmask(mask[0]));
  tag_array_ext tags (.RW0_addr(addr[1:0]), .RW0_en(en), .RW0_clk(clk), .RW0_wmode(wmode), .RW0_wdata(wdata[24:0]), .RW0_rdata(tag), .RW0_wmask(mask[0]));

  reg [31:0] expected_bytes [0:63], expected_words [0:63];
  reg [24:0] expected_tags [0:3];
  reg [31:0] byte_value, word_value;
  reg [24:0] tag_value;
  reg reading = 0;
  integer cycle, lane, reads = 0, writes = 0, errors = 0, seed = 1;

  always #10 clk = ~clk;

  task drive(input next_en, input next_wmode, input [5:0] next_addr, input [31:0] next_wdata, input [3:0] next_mask);
    begin
      @(negedge clk); #5;
      en = next_en; wmode = next_wmode; addr = next_addr; wdata = next_wdata; mask = next_mask;
    end
  endtask

  // Samples the outputs just before the edge that ends the cycle after a read.
  always @(posedge clk) begin
    if (reading) begin
      reads = reads + 1;
      if (word !== byte_value) errors = errors + 1;
      if (plain !== word_value) errors = errors + 1;
      if (tag !== tag_value) errors = errors + 1;
    end
    reading = en && !wmode;
    byte_value = expected_bytes[addr]; word_value = expected_words[addr]; tag_value = expected_tags[addr[1:0]];
    if (en && wmode) begin
      writes = writes + 1;
      for (lane = 0; lane < 4; lane = lane + 1) if (mask[lane]) expected_bytes[addr][8*lane +: 8] = wdata[8*lane +: 8];
      if (mask[0]) begin expected_words[addr] = wdata; expected_tags[addr[1:0]] = wdata[24:0]; end
    end
  end

  initial begin
    for (cycle = 0; cycle < 64; cycle = cycle + 1) drive(1, 1, cycle, $random(seed), 4'hf);
    for (cycle = 0; cycle < 64; cycle = cycle + 1) drive(1, 0, cycle, $random(seed), $random(seed));
    for (cycle = 0; cycle < 20000; cycle = cycle + 1)
      drive($random(seed) & 3, $random(seed), $random(seed), $random(seed), $random(seed));
    for (cycle = 0; cycle < 64; cycle = cycle + 1) drive(1, 0, cycle, 0, 0);
    drive(0, 0, 0, 0, 0); @(posedge clk); @(posedge clk);
    $display("reads %0d writes %0d errors %0d", reads, writes, errors);
    $finish;
  end
endmodule
