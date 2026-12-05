// swift-tools-version: 6.0
// Liang data layer, forked from ClaudeBarKit (see UPSTREAM.md). AWS and Leaderboard modules dropped.
import PackageDescription

let mocking: [SwiftSetting] = [.define("MOCKING", .when(configuration: .debug))]
let mockable: Target.Dependency = .product(name: "Mockable", package: "Mockable")
let crypto: Target.Dependency = .product(name: "Crypto", package: "swift-crypto")

let package = Package(
    name: "Liang",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LiangKit", targets: ["Quotas", "Diagnostics", "DataSources", "Providers"]),
        // Shared quota refresh, account attribution, snapshot recovery and history.
        .library(name: "LiangCore", targets: ["LiangCore", "LiangSupport"]),
        // The quota rings, hover capsule, detail cards, Other-group card and full dashboard,
        // for any SwiftUI app. Depends on the value types in Quotas alone: it reads nothing.
        .library(name: "LiangUI", targets: ["LiangUI"]),
        .executable(name: "liang-probe", targets: ["LiangProbe"]),
        .executable(name: "Liang", targets: ["Liang"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Kolos65/Mockable.git", from: "0.5.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "1.0.0" ..< "6.0.0"),
        // Codex compresses a cold session log in place (`rollout-*.jsonl.zst`).
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7"),
    ],
    targets: [
        .target(name: "CQuickJS", path: "Vendor/CQuickJS", exclude: ["VERSION", "LICENSE"], sources: ["quickjs-amalgam.c"]),
        .target(name: "CSQLite", path: "Vendor/CSQLite", exclude: ["VERSION", "LICENSE"], sources: ["sqlite3.c"],
                cSettings: [.define("SQLITE_OMIT_LOAD_EXTENSION"), .define("SQLITE_DQS", to: "3"), .define("SQLITE_ENABLE_MATH_FUNCTIONS")]),
        .target(name: "CSMC", path: "Vendor/CSMC", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "Quotas", path: "Modules/Quotas/Sources"),
        .target(name: "Diagnostics", path: "Modules/Diagnostics/Sources"),
        .target(name: "DataSources",
                dependencies: ["Quotas", "Diagnostics", "CQuickJS", "CSQLite", mockable,
                               .product(name: "Subprocess", package: "swift-subprocess"), crypto,
                               .product(name: "libzstd", package: "zstd")],
                path: "Modules/DataSources/Sources", swiftSettings: mocking),
        .target(name: "Providers", dependencies: ["Quotas", "DataSources", "Diagnostics", mockable, crypto],
                path: "Modules/Providers", exclude: ["Tests"], sources: ["Sources"], resources: [.process("Resources")],
                swiftSettings: mocking),
        // liang-probe — refreshes providers once and prints their snapshots; checks the data layer without a UI.
        .target(name: "LiangSupport", dependencies: ["Providers", "Quotas"], path: "Sources/LiangSupport"),
        .executableTarget(name: "LiangProbe", dependencies: ["Providers", "Quotas", "LiangSupport"], path: "Sources/LiangProbe"),
        // LiangUI — the views, drawing rows an app hands them (docs/LiangUI.md).
        .target(name: "LiangUI", dependencies: ["Quotas"], path: "Sources/LiangUI",
                resources: [.copy("Resources/Logos"), .copy("Resources/aa-model-colors.json")]),
        .target(name: "LiangCore", dependencies: ["DataSources", "Providers", "Quotas", "LiangSupport", "LiangUI"],
                path: "Sources/LiangCore"),
        // LiangUIDemo — the smallest app that embeds LiangUI, drawn from synthetic rows.
        .executableTarget(name: "LiangUIDemo", dependencies: ["LiangUI", "Quotas"], path: "Sources/LiangUIDemo"),
        // The data layer's tests: usage logs, price lists, readers (run with the CLT framework flags, see AGENTS.md).
        .testTarget(name: "DataSourcesTests", dependencies: ["DataSources", "Quotas"], path: "Modules/DataSources/Tests"),
        .testTarget(name: "LiangUITests", dependencies: ["LiangUI", "Quotas"], path: "Tests/LiangUITests"),
        // Liang — the menu bar app.
        .executableTarget(name: "Liang", dependencies: ["Providers", "Quotas", "DataSources", "LiangSupport", "LiangUI", "LiangCore", "CSMC"], path: "Sources/Liang",
                          resources: [.copy("Resources/vps_probe.py")]),
        .testTarget(name: "LiangTests", dependencies: ["Liang", "LiangCore", "DataSources", "Providers", "LiangSupport", "LiangUI", "Quotas"], path: "Tests/LiangTests"),
    ]
)
