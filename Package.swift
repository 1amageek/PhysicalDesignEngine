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
    revision: "8879f07079057e24e9e8521ed2c706ccedd877f8"
)

let swiftMaskDataDependency: Package.Dependency = .package(
    url: "https://github.com/1amageek/swift-mask-data.git",
    revision: "4d6f160e405707220589ea0fcbf71c959204b610"
)

let package = Package(
    name: "PhysicalDesignEngine",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "PhysicalDesignLogicHandoff", targets: ["PhysicalDesignLogicHandoff"]),
        .library(name: "PhysicalDesignCore", targets: ["PhysicalDesignCore"]),
        .library(name: "FloorplanEngine", targets: ["FloorplanEngine"]),
        .library(name: "PlacementEngine", targets: ["PlacementEngine"]),
        .library(name: "CTSEngine", targets: ["CTSEngine"]),
        .library(name: "RoutingEngine", targets: ["RoutingEngine"]),
        .library(name: "PhysicalECO", targets: ["PhysicalECO"]),
        .library(name: "PhysicalDFM", targets: ["PhysicalDFM"]),
        .library(name: "PhysicalDesignEngine", targets: ["PhysicalDesignEngine"]),
        .library(name: "PhysicalDesignCLISupport", targets: ["PhysicalDesignCLISupport"]),
        .executable(name: "physical-design", targets: ["PhysicalDesignCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/1amageek/swift-osdi.git", exact: "2.0.0"),
        .package(url: "https://github.com/1amageek/LogicEngine.git", revision: "ee9e0d1de4f09f86b1d8218b7f1c2fd6c346f15b"),
        circuiteFoundationDependency,
        logicDesignDependency,
        pdkKitDependency,
        swiftMaskDataDependency,
        .package(url: "https://github.com/1amageek/CoreSpice.git", revision: "1c60e695ea2e98baedae1de844c28d7ffc620b99"),
        .package(url: "https://github.com/1amageek/PEXEngine.git", revision: "ea504ca629048114524298476e2129914ea8fcf9"),
        .package(url: "https://github.com/1amageek/DRCEngine.git", revision: "3bf2a6bca3f94fa752d80d47b741c960b2023c34"),
        .package(url: "https://github.com/1amageek/TimingEngine.git", revision: "47240713861b8711d1e15529139afd32ec3ac707"),
        .package(url: "https://github.com/1amageek/semiconductor-layout.git", revision: "0f0d5d556e8c130fbfeb2f8d427d8915b2823aa5"),
    ],
    targets: [
        .target(name: "PhysicalDesignModel"),
        .target(name: "PhysicalDesignChecks", dependencies: ["PhysicalDesignModel"]),
        .target(name: "PhysicalDesignConstruction", dependencies: ["PhysicalDesignModel"]),
        .target(name: "PhysicalDesignPublication"),
        .target(name: "PhysicalDesignTestSupport", dependencies: ["PhysicalDesignModel"], path: "Tests/PhysicalDesignTestSupport"),
        .testTarget(name: "PhysicalDesignChecksTests", dependencies: ["PhysicalDesignModel", "PhysicalDesignChecks", "PhysicalDesignTestSupport"]),
        .testTarget(name: "PhysicalDesignConstructionTests", dependencies: ["PhysicalDesignModel", "PhysicalDesignChecks",
            "PhysicalDesignConstruction", "PhysicalDesignTestSupport"]),
        .testTarget(name: "PhysicalDesignPublicationTests", dependencies: ["PhysicalDesignPublication"]),
        .target(name: "PhysicalDesignLogicHandoff", dependencies: ["PhysicalDesignCore",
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
        .testTarget(name: "PhysicalLogicHandoffTests", dependencies: ["PhysicalDesignLogicHandoff", "PhysicalDesignCore",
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
        .target(
            name: "PhysicalDesignCore",
            dependencies: [
                .product(name: "TimingCore", package: "TimingEngine"),
                .product(name: "STAEngine", package: "TimingEngine"),
                .product(name: "PEXNative", package: "PEXEngine"),
                .product(name: "PEXCore", package: "PEXEngine"),
                .product(name: "PEXParsers", package: "PEXEngine"),
                .product(name: "DRCNative", package: "DRCEngine"),
                .product(name: "DRCCore", package: "DRCEngine"),
                .product(name: "CoreSpice", package: "CoreSpice"),
                .product(name: "LayoutCore", package: "semiconductor-layout"),
                .product(name: "LayoutTech", package: "semiconductor-layout"),
                .product(name: "LayoutVerify", package: "semiconductor-layout"),
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationCrypto", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFileSystem", package: "CircuiteFoundation"),
                .product(name: "LogicIR", package: "LogicDesign"),
                .product(name: "LogicDesignSerialization", package: "LogicDesign"),
                .product(name: "PDKCore", package: "PDKKit"),
                .product(name: "LEF", package: "swift-mask-data"),
                .product(name: "DEF", package: "swift-mask-data"),
                .product(name: "MaskGeometry", package: "swift-mask-data")
            ],
            exclude: ["DESIGN.md", "TechnologyConstraints/DESIGN.md", "ProcessInputs/DESIGN.md", "MasterGeometry/DESIGN.md", "ProcessGeometry/DESIGN.md", "LegalPlacement/DESIGN.md", "RoutingGeometry/DESIGN.md", "RoutingSourceAdoption/DESIGN.md", "ClockTreeSynthesis/DESIGN.md", "StandardLayoutExport/DESIGN.md", "RepairMeasurement/DESIGN.md", "DEFImport/DESIGN.md"]
        ),
        .target(
            name: "FloorplanEngine",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "PlacementEngine",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "CTSEngine",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "RoutingEngine",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "PhysicalECO",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "PhysicalDFM",
            dependencies: ["PhysicalDesignCore"]
        ),
        .target(
            name: "PhysicalDesignEngine",
            dependencies: ["PhysicalDesignCore", "FloorplanEngine", "PlacementEngine", "CTSEngine", "RoutingEngine", "PhysicalECO", "PhysicalDFM"]
        ),
        .target(
            name: "PhysicalDesignCLISupport",
            dependencies: ["PhysicalDesignCore", "PhysicalDesignEngine"]
        ),
        .executableTarget(
            name: "PhysicalDesignCLI",
            dependencies: ["PhysicalDesignCLISupport"]
        ),
        .testTarget(
            name: "PhysicalDesignEngineTests",
            dependencies: [
                "PhysicalDesignCore",
                .product(name: "CircuiteFoundation", package: "CircuiteFoundation"),
                .product(name: "CircuiteFoundationFoundation", package: "CircuiteFoundation"),
                "FloorplanEngine",
                "PlacementEngine",
                "CTSEngine",
                "RoutingEngine",
                "PhysicalECO",
                "PhysicalDFM",
                "PhysicalDesignEngine",
                "PhysicalDesignCLISupport"
            ],
            resources: [.copy("../../Fixtures")]
        ),
    ]
)
