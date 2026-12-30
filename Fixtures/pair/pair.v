module pair (in, out);
  input in; output out; wire n1;
  INV u1 (.A(in), .Y(n1));
  INV u2 (.A(n1), .Y(out));
endmodule
