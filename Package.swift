// swift-tools-version: 6.4
import PackageDescription

let circuiteFoundationDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/CircuiteFoundation.git",
    exact: "26.1021.1"
)

let logicDesignDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/LogicDesign.git",
    revision: "2fa6809f5ae3228a87013299cc82f0964b440ce0"
)

let pdkKitDependency: Package.Dependency = .package(url: "https://github.com/1amageek/PDKKit.git",
    revision: "0b9c416d161f8fff919e920e639953e0a7740904"
)

let swiftMaskDataDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/swift-mask-data.git",
    revision: "2132b5c199cc42c6a992afebee8b9fd490d95719"
)

let package = Package(
    name: "PhysicalDesignEngine",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "PhysicalDesignEngine", targets: ["PhysicalDesignEngine", "PhysicalDesignModel", "PhysicalDesignConstruction",
                                                         "PhysicalDesignInterchange", "PhysicalDesignPublication"]),
        .library(name: "PhysicalDesignLogicHandoff", targets: ["PhysicalDesignLogicHandoff"]),
        .library(name: "PhysicalDesignCLISupport", targets: ["PhysicalDesignCLISupport"]),
        .executable(name: "physical-design", targets: ["PhysicalDesignCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/1amageek/swift-osdi.git", exact: "2.0.0"),
        .package(url: "https://github.com/1amageek/LogicEngine.git", revision: "92da0f97955ed699eb47d49322440966e4a9d4a8"),
        circuiteFoundationDependency,
        logicDesignDependency,
        pdkKitDependency,
        swiftMaskDataDependency,
        .package(url: "https://github.com/1amageek/CoreSpice.git", revision: "1c60e695ea2e98baedae1de844c28d7ffc620b99"),
        .package(url: "https://github.com/1amageek/PEXEngine.git", revision: "d4a3d0e40dcc063d890c0bf8b4a6af3723ef58b5"),
        .package(url: "https://github.com/1amageek/TimingEngine.git", revision: "cc86d10e967e9fc700e9b024ab212a6e0613d5ba"),
    ],
    targets: [
        .target(name: "PhysicalDesignModel"),
        .target(name: "PhysicalDesignChecks", dependencies: ["PhysicalDesignModel"]),
        .target(name: "PhysicalDesignConstruction", dependencies: ["PhysicalDesignModel"]),
        .target(name: "PhysicalDesignPublication"),
        .target(name: "PhysicalDesignInterchange", dependencies: [
            "PhysicalDesignModel",
            .product(name: "DEF", package: "swift-mask-data"),
            .product(name: "GDSII", package: "swift-mask-data"),
            .product(name: "LEF", package: "swift-mask-data"),
            .product(name: "LayoutIR", package: "swift-mask-data"),
            .product(name: "OASIS", package: "swift-mask-data"),
            .product(name: "TechIR", package: "swift-mask-data"),
        ]),
        .target(name: "PhysicalDesignEngine", dependencies: [
            "PhysicalDesignModel", "PhysicalDesignChecks", "PhysicalDesignConstruction", "PhysicalDesignInterchange",
            "PhysicalDesignPublication",
            .product(name: "LEF", package: "swift-mask-data"),
            .product(name: "PDKCore", package: "PDKKit"),
            .product(name: "SetupAnalysis", package: "TimingEngine"),
            .product(name: "TimingCore", package: "TimingEngine"),
        ]),
        .target(name: "PhysicalDesignCLISupport", dependencies: ["PhysicalDesignEngine", "PhysicalDesignModel", "PhysicalDesignPublication"]),
        .executableTarget(name: "PhysicalDesignCLI", dependencies: ["PhysicalDesignCLISupport"]),
        .target(name: "PhysicalDesignTestSupport", dependencies: ["PhysicalDesignModel"], path: "Tests/PhysicalDesignTestSupport"),
        .testTarget(name: "PhysicalDesignModelTests", dependencies: ["PhysicalDesignModel", "PhysicalDesignTestSupport"]),
        .testTarget(name: "PhysicalDesignChecksTests", dependencies: ["PhysicalDesignModel", "PhysicalDesignChecks", "PhysicalDesignTestSupport"]),
        .testTarget(name: "PhysicalDesignConstructionTests", dependencies: ["PhysicalDesignModel", "PhysicalDesignChecks",
            "PhysicalDesignConstruction", "PhysicalDesignTestSupport"]),
        .testTarget(name: "PhysicalDesignPublicationTests", dependencies: ["PhysicalDesignPublication"]),
        .testTarget(name: "PhysicalDesignInterchangeTests", dependencies: [
            "PhysicalDesignChecks", "PhysicalDesignInterchange", "PhysicalDesignModel", "PhysicalDesignTestSupport",
            .product(name: "GDSII", package: "swift-mask-data"),
            .product(name: "LayoutIR", package: "swift-mask-data"),
            .product(name: "OASIS", package: "swift-mask-data"),
        ]),
        .testTarget(name: "PhysicalDesignEngineTests", dependencies: [
            "PhysicalDesignCLISupport", "PhysicalDesignEngine", "PhysicalDesignModel", "PhysicalDesignConstruction",
            "PhysicalDesignInterchange", "PhysicalDesignPublication", "PhysicalDesignTestSupport",
            .product(name: "PDKCore", package: "PDKKit"),
            .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
            .product(name: "SetupAnalysis", package: "TimingEngine"),
            .product(name: "TimingCore", package: "TimingEngine"),
        ]),
        .target(name: "PhysicalDesignLogicHandoff", dependencies: ["PhysicalDesignModel", "PhysicalDesignPublication",
            .product(name: "CoreSpice", package: "CoreSpice"),
            .product(name: "CoreSpiceIO", package: "CoreSpice"),
            .product(name: "PEXCore", package: "PEXEngine"),
            .product(name: "PEXParsers", package: "PEXEngine"),
            .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
            .product(name: "TimingCore", package: "TimingEngine"),
            .product(name: "STAEngine", package: "TimingEngine"),
            .product(name: "LogicProof", package: "LogicEngine"),
            .product(name: "LogicSimulation", package: "LogicEngine"),
            .product(name: "LogicEngineRuntime", package: "LogicEngine"),
            .product(name: "LogicIR", package: "LogicDesign"),
            .product(name: "LogicKernelCore", package: "LogicDesign"),
            .product(name: "LogicDesignSerialization", package: "LogicDesign"),
            .product(name: "CircuiteFoundation", package: "CircuiteFoundation")], exclude: ["DESIGN.md", "CheckedCandidatePersistence/DESIGN.md", "WholeCandidateFlow/DESIGN.md"],
            swiftSettings: [.enableExperimentalFeature("Lifetimes"), .enableExperimentalFeature("LifetimeDependence")]),
        .testTarget(name: "PhysicalLogicHandoffTests", dependencies: ["PhysicalDesignLogicHandoff", "PhysicalDesignModel", "PhysicalDesignPublication", "PhysicalDesignTestSupport",
            .product(name: "CoreSpice", package: "CoreSpice"),
            .product(name: "CoreSpiceIO", package: "CoreSpice"),
            .product(name: "OSDIContracts", package: "swift-osdi"),
            .product(name: "OSDIRuntime", package: "swift-osdi"),
            .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
            .product(name: "PEXNative", package: "PEXEngine"),
            .product(name: "PEXParsers", package: "PEXEngine"),
            .product(name: "TimingCore", package: "TimingEngine"),
            .product(name: "STAEngine", package: "TimingEngine"),
            .product(name: "DEF", package: "swift-mask-data"),
            .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
            .product(name: "PDKCore", package: "PDKKit"),
            .product(name: "PEXCore", package: "PEXEngine"),
            .product(name: "LogicProof", package: "LogicEngine"),
            .product(name: "LogicSimulation", package: "LogicEngine"),
            .product(name: "LogicEngineCore", package: "LogicEngine"),
            .product(name: "LogicEngineRuntime", package: "LogicEngine"),
            .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
            .product(name: "LogicIR", package: "LogicDesign")], resources: [.copy("Fixtures")]),
    ]
)
