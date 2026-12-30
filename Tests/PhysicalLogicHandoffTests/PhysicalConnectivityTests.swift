import PhysicalDesignLogicHandoff
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct PhysicalConnectivityTests {
    private let masters = ReferenceDesign.rules.masters

    @Test func stateGivesEverySignalConnectionAndNoPhysicalOnlyCell() throws {
        var state = ReferenceDesign.state
        state.instances.append(.init(name: "tap", master: "TAP", origin: .physicalOnly))
        let connectivity = try PhysicalConnectivity(state, masters: masters)
        #expect(connectivity.topCell == state.designName)
        #expect(Set(connectivity.cells.map(\.id)) == ["u1", "u2"])
        #expect(connectivity.pins.count == state.nets.map(\.terminals.count).reduce(0, +))
        let output = try #require(connectivity.pins.first { $0.id == "u1/Y" })
        #expect(output.cellID == "u1" && output.name == "Y" && output.direction == .output && output.netID == "n1")
        let port = try #require(connectivity.pins.first { $0.id == "in" })
        #expect(port.cellID == nil && port.direction == .input)
        for net in connectivity.nets {
            #expect(Set(net.pinIDs) == Set(connectivity.pins.filter { $0.netID == net.id }.map(\.id)))
        }
    }

    @Test func declarationOrderHasNoEffect() throws {
        var state = ReferenceDesign.state
        let expected = try PhysicalConnectivity(state, masters: masters)
        state.instances.reverse()
        state.nets.reverse()
        #expect(try PhysicalConnectivity(state, masters: masters) == expected)
    }

    @Test func unknownTerminalsAreRefused() {
        var pin = ReferenceDesign.state
        pin.nets[0].terminals.append(.pin(instance: "u1", pin: "Q"))
        #expect(throws: PhysicalLogicHandoffError.self) { try PhysicalConnectivity(pin, masters: masters) }
        var port = ReferenceDesign.state
        port.nets[0].terminals.append(.port("other"))
        #expect(throws: PhysicalLogicHandoffError.self) { try PhysicalConnectivity(port, masters: masters) }
    }
}
