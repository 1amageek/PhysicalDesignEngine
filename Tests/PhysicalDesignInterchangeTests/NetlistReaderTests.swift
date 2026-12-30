import PhysicalDesignInterchange
import PhysicalDesignModel
import Testing

@Suite struct NetlistReaderTests {
    private func read(_ text: String) throws -> MappedDesign { try NetlistReader().read(Array(text.utf8), top: "m") }

    @Test func vectorPortsKeepEveryBit() throws {
        let design = try read("""
        /* header */ module m (a, y, \\odd.name );
          input [1:0] a; // two bits
          output [0:1] y;
          inout \\odd.name ;
          wire [1:0] a;
          (* keep *) INV u0 (.A(a[1]), .Y(y[0]));
          INV \\u[1] (.A(a[0]), .Y(n), .Z());
          INV u2 (.A(n), .Y(\\odd.name ));
          TAP t ();
        endmodule
        """)
        #expect(design.ports == [
            .init(name: "a[0]", direction: .input, net: "a[0]"), .init(name: "a[1]", direction: .input, net: "a[1]"),
            .init(name: "odd.name", direction: .bidirectional, net: "odd.name"),
            .init(name: "y[0]", direction: .output, net: "y[0]"), .init(name: "y[1]", direction: .output, net: "y[1]"),
        ])
        #expect(design.instances.map(\.name) == ["t", "u0", "u2", "u[1]"])
        #expect(design.instances[3].connections == ["A": "a[0]", "Y": "n"])
        #expect(design.terminals()["a[1]"] == [.port("a[1]"), .pin(instance: "u0", pin: "A")])
    }

    @Test func headerDeclarationsMatchBodyDeclarations() throws {
        let header = try read("module m (input wire [1:0] a, output y); INV u (.A(a[1]), .Y(y)); endmodule")
        let body = try read("module m (a, y); input [1:0] a; output y; INV u (.A(a[1]), .Y(y)); endmodule")
        #expect(header == body)
    }

    @Test(arguments: [
        ("design_name_mismatch", "module other (); endmodule"),
        ("netlist_syntax", "module m (y); output y; assign y = 1'b0; endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A(1'b0), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A({y, y}), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV #(2) u (.Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (y); endmodule"),
        ("netlist_syntax", "module m (y); output y; supply0 g; endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.Y(y));"),
        ("netlist_syntax", "module m (); /* open"),
        ("netlist_syntax", "module m (y); output [W:0] y; endmodule"),
        ("vector_connection", "module m (y); output [1:0] y; INV u (.Y(y)); endmodule"),
        ("undeclared_bit", "module m (y); output [1:0] y; INV u (.Y(y[2])); endmodule"),
        ("undeclared_bit", "module m (y); output y; INV u (.Y(y[0])); endmodule"),
        ("ambiguous_name", "module m (y); output [1:0] y; INV u (.Y(\\y[0] )); endmodule"),
        ("repeated_pin", "module m (y); output y; INV u (.Y(y), .Y(y)); endmodule"),
        ("repeated_instance", "module m (y); output y; INV u (.Y(y)); INV u (.A(y)); endmodule"),
        ("repeated_declaration", "module m (y); output y; input y; endmodule"),
        ("port_declaration", "module m (y); INV u (.Y(y)); endmodule"),
        ("port_declaration", "module m (); output y; endmodule"),
        ("not_flat", "module m (); endmodule module sub (); endmodule"),
    ])
    func unsupportedSourcesAreRefused(_ code: String, _ text: String) {
        #expect { try read(text) } throws: { ($0 as? Refusal)?.code == code }
    }
}
