import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct NetlistReaderTests {
    private func read(_ text: String) throws -> MappedDesign { try NetlistReader(budget: .ample).read(Array(text.utf8), top: "m") }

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

    /// The two orders differ, so a reader that guesses one of them fails.
    @Test func declaredPortsGiveTheBitOrderOfAConnection() throws {
        let design = try read("""
        module down (A, B); input [2:0] A; input B; endmodule
        module m (a, y);
          input [3:0] a;
          output y;
          down u0 (.A({a[0], \\n[7] , y}), .B(y));
          up u1 (.A({a[3:2], y}));
          down u2 (.A(a[2:0]), .B({y}));
        endmodule
        module up (input [0:2] A); endmodule
        """)
        #expect(design.instances.map(\.connections) == [
            ["A[2]": "a[0]", "A[1]": "n[7]", "A[0]": "y", "B": "y"],
            ["A[0]": "a[3]", "A[1]": "a[2]", "A[2]": "y"],
            ["A[2]": "a[2]", "A[1]": "a[1]", "A[0]": "a[0]", "B": "y"],
        ])
    }

    @Test(arguments: [
        ("design_name_mismatch", "module other (); endmodule"),
        ("netlist_syntax", "module m (y); output y; assign y = 1'b0; endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A(1'b0), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A({y, 1'b0}), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A({y, y), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A({}), .Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.A({2{y}}), .Y(y)); endmodule"),
        ("undeclared_bit_order", "module m (y); output y; INV u (.A({y, y}), .Y(y)); endmodule"),
        ("undeclared_pin", "module m (y); output y; C u (.B(y)); endmodule module C (A); input A; endmodule"),
        ("connection_width", "module m (y); output y; C u (.A(y)); endmodule module C (A); input [1:0] A; endmodule"),
        ("connection_width", "module m (y); output y; C u (.A({y, y})); endmodule module C (A); input A; endmodule"),
        ("reversed_part", "module m (y); output [3:0] y; C u (.A(y[0:1])); endmodule module C (A); input [1:0] A; endmodule"),
        ("undeclared_bit", "module m (y); output [3:0] y; C u (.A(y[4:3])); endmodule module C (A); input [1:0] A; endmodule"),
        ("netlist_syntax", "module m (y); output y; INV #(2) u (.Y(y)); endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (y); endmodule"),
        ("netlist_syntax", "module m (y); output y; supply0 g; endmodule"),
        ("netlist_syntax", "module m (y); output y; INV u (.Y(y));"),
        ("netlist_syntax", "module m (); /* open"),
        ("netlist_syntax", "module m (y); output [W:0] y; endmodule"),
        ("undeclared_bit_order", "module m (y); output [1:0] y; INV u (.Y(y)); endmodule"),
        ("undeclared_bit", "module m (y); output [1:0] y; INV u (.Y(y[2])); endmodule"),
        ("undeclared_bit", "module m (y); output y; INV u (.Y(y[0])); endmodule"),
        ("ambiguous_name", "module m (y); output [1:0] y; INV u (.Y(\\y[0] )); endmodule"),
        ("ambiguous_name", "module m (y); output y; INV v (.A(y), .Y(\\a[0] )); wire [1:0] a; INV u (.A(a[0]), .Y(y)); endmodule"),
        ("ambiguous_name", "module m (y); output y; wire \\a[0] ; wire [1:0] a; INV u (.A(a[0]), .Y(y)); endmodule"),
        ("undeclared_bit_order", "module m (y); output y; INV u (.A(a), .Y(y)); wire [1:0] a; endmodule"),
        ("repeated_pin", "module m (y); output y; INV u (.Y(y), .Y(y)); endmodule"),
        ("repeated_instance", "module m (y); output y; INV u (.Y(y)); INV u (.A(y)); endmodule"),
        ("repeated_declaration", "module m (y); output y; input y; endmodule"),
        ("port_declaration", "module m (y); INV u (.Y(y)); endmodule"),
        ("port_declaration", "module m (); output y; endmodule"),
        ("not_flat", "module m (); endmodule module sub (y); output y; INV u (.Y(y)); endmodule"),
        ("repeated_module", "module m (); endmodule module m (); endmodule"),
        ("repeated_module", "module m (); endmodule module C (); endmodule module C (); endmodule"),
    ])
    func unsupportedSourcesAreRefused(_ code: String, _ text: String) {
        #expect { try read(text) } throws: { ($0 as? Refusal)?.code == code }
    }

    /// A name has the same meaning before and after its declaration.
    @Test func declarationsCanFollowTheirUse() throws {
        let interface = " module C (A); input [1:0] A; endmodule"
        let before = try read("module m (y); output y; C u (.A(a)); INV v (.A(a[0]), .Y(y)); wire [1:0] a; endmodule" + interface)
        let after = try read("module m (y); output y; wire [1:0] a; C u (.A(a)); INV v (.A(a[0]), .Y(y)); endmodule" + interface)
        #expect(before == after)
        #expect(before.instances.first?.connections == ["A[1]": "a[1]", "A[0]": "a[0]"])
        // An index outside the range, or with another spelling, is no bit of the vector.
        #expect(try read("module m (y); output y; wire [1:0] a; INV u (.A(\\a[2] ), .B(\\a[00] ), .Y(y)); endmodule").instances[0].connections["A"] == "a[2]")
    }

    /// A declaration costs nothing until its bits are used, and their use counts.
    @Test func wideVectorsAreCounted() throws {
        let budget = ExecutionBudget(.init(seconds: 10, work: 100_000, memoryBytes: 4_000_000_000))
        let unused = "module m (y); output y; wire [9223372036854775807:0] a; INV u (.A(a[7]), .Y(y)); endmodule"
        #expect(try NetlistReader(budget: budget).read(Array(unused.utf8), top: "m").instances.count == 1)
        for text in ["module m (a); input [9223372036854775807:0] a; endmodule",
                     "module m (y); output y; wire [9223372036854775807:0] a; INV u (.A(a), .Y(y)); endmodule"] {
            #expect(throws: ExecutionBudget.Exhausted.self) { try NetlistReader(budget: budget).read(Array(text.utf8), top: "m") }
        }
    }
}
