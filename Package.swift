// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FanWorkbench",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FanWorkbench", targets: ["FanWorkbench"]),
        .executable(name: "FanSession", targets: ["FanSession"])
    ],
    targets: [
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "FanCore", dependencies: ["CSMC"]),
        .executableTarget(name: "FanSession", dependencies: ["FanCore", "CSMC"]),
        .target(name: "FangxiaAppearance"),
        .target(name: "ExplorerCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "FangxiaExplorer", dependencies: ["ExplorerCore", "FangxiaAppearance"],
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "FangxiaRoutes", dependencies: ["FangxiaAppearance"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "FanWorkbench", dependencies: ["FanCore", "CSMC", "FangxiaAppearance", "FangxiaExplorer", "FangxiaRoutes"]),
        .testTarget(name: "FanCoreTests", dependencies: ["FanCore", "CSMC"]),
        .testTarget(name: "WorkbenchTests", dependencies: ["FanWorkbench", "FanCore", "FangxiaAppearance", "ExplorerCore", "FangxiaExplorer", "FangxiaRoutes"])
    ]
)
