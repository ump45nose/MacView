// swift-tools-version: 6.0
// MacView 的 Core 包。模块划分与依赖见 docs/architecture.md §2。
import PackageDescription

let modules: [(name: String, dependencies: [String])] = [
    ("MVFoundation", []),
    ("MVIO", ["MVFoundation"]),
    ("MVMetadata", ["MVFoundation"]),
    ("MVMedia", ["MVFoundation", "MVMetadata"]),
    ("MVFileOps", ["MVFoundation", "MVIO", "MVMetadata", "MVMedia"]),
    ("MVArchive", ["MVFoundation", "MVIO"]),
    ("MVCache", ["MVFoundation", "GRDB"]),
    ("MVPipeline", ["MVFoundation", "MVIO", "MVMedia", "MVCache"]),
    ("MVSettings", ["MVFoundation", "GRDB"]),
    ("MVScripting", ["MVFoundation", "MVSettings"]),
    ("MVPlugins", ["MVFoundation", "MVIO", "MVSettings", "MVScripting", "MVPipeline"]),
    ("MVCommands", ["MVFoundation"]),
    ("MVLayout", ["MVFoundation", "MVSettings"]),
    ("MVReading", ["MVFoundation", "MVIO", "MVMedia", "MVCache", "MVPipeline", "MVSettings"]),
    ("MVLibraryData", ["MVFoundation", "MVIO", "MVCache", "MVReading", "GRDB"]),
    ("MVSearch", ["MVFoundation", "MVIO", "MVMedia", "MVCache"]),
    ("MVServices", ["MVFoundation", "MVIO", "MVFileOps", "MVArchive", "MVMedia", "MVMetadata", "MVCache", "MVPipeline", "MVSettings", "MVCommands", "MVReading", "MVLibraryData", "MVSearch", "MVScripting", "MVPlugins", "GRDB"]),
    ("MVTestSupport", ["MVFoundation", "MVIO", "MVMedia", "MVCache", "MVPipeline", "MVSettings", "MVCommands", "MVReading", "MVServices", "MVLibraryData", "MVSearch"]),
]

/// 测试另外需要的目标：MVIO 的测试要启动辅助进程，MVMedia 的测试要读夹具。
let testExtras: [String: [Target.Dependency]] = [
    "MVIO": ["mvio-helper"],
    "MVMedia": ["MVTestSupport", "MVMetadata"],
    "MVCache": ["mvtest-writer"],
    "MVSettings": ["mvtest-writer"],
    "MVArchive": ["MVTestSupport"],
    "MVPipeline": ["MVTestSupport"],
    "MVReading": ["MVTestSupport"],
    "MVSearch": ["MVMetadata", "MVTestSupport"],
    "MVServices": ["MVTestSupport", "mvio-helper"],
    "MVLibraryData": [.product(name: "GRDB", package: "GRDB.swift")],
    "MVPlugins": ["MVArchive", "MVCache", "MVMedia", "MVTestSupport"],
]

let package = Package(
    name: "MacViewKit",
    platforms: [.macOS("27.0")],
    products: modules.map { Product.library(name: $0.name, targets: [$0.name]) }
        + [.executable(name: "mvbench", targets: ["mvbench"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.11.1"),
    ],
    targets: modules.flatMap { module -> [Target] in
        [
            .target(name: module.name, dependencies: module.dependencies.map {
                $0 == "GRDB" ? .product(name: "GRDB", package: "GRDB.swift") : .target(name: $0)
            }, resources: module.name == "MVScripting" ? [.process("Resources")] : []),
            .testTarget(name: "\(module.name)Tests", dependencies: [.target(name: module.name)] + (testExtras[module.name] ?? [])),
        ]
    } + [
        .executableTarget(name: "mvio-helper", dependencies: ["MVIO"]),
        .executableTarget(name: "mvtest-writer", dependencies: ["MVCache", "MVSettings"]),
        .executableTarget(
            name: "mvbench",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                "MVFoundation",
                "MVIO",
                "MVFileOps",
                "MVMedia",
                "MVCache",
                "MVPipeline",
                "MVArchive",
                "MVSettings",
                "MVReading",
                "MVLibraryData",
                "MVServices",
                "MVTestSupport",
            ]
        ),
        .testTarget(name: "mvbenchTests", dependencies: ["mvbench", "MVTestSupport"]),
    ]
)
