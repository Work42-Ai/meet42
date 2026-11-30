// swift-tools-version: 6.2
//
// meet42 — the Work42 meeting plugin. Its command-line tool and the libraries only it used (`meet42`, `Meet42Kit`,
// `Meet42Capture`) were removed in WOR-912: since 2.4.0 the plugin reads the calendar, records and transcribes through
// Work42's services, and agents use the plugin's `calendar` and `recordings` tools.
//
// The plugin's extension sources (work42-plugin/extension/Sources) are built here as the `Meet42Widgets` library the
// Work42 iPad app links (macOS 15, iOS 26). The extension compiles on its own from that folder against the app's SDK
// frameworks, so the folder stays the single source of the plugin's widgets: it is one SwiftPM target (`Meet42PluginWidgets`)
// built from the same files, minus `Extension.swift` (the extension's `@main`, which needs ExtensionKit), and
// `Sources/Meet42Widgets` maps a widget id to its view.

import Foundation
import PackageDescription

// The public SDK is two independent packages (see work42/app/Package.swift for why). `WORK42_SDK_PATH` selects
// another checkout; otherwise the sibling `work42-sdk` next to this repository is used. Without an SDK checkout the
// package has no targets.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let work42SDKRoot = ProcessInfo.processInfo.environment["WORK42_SDK_PATH"]
    .flatMap { $0.isEmpty ? nil : $0 }
    ?? "\(packageRoot)/../work42-sdk"
let hasSDK = FileManager.default.fileExists(atPath: "\(work42SDKRoot)/Work42PluginKit/Package.swift")
    && FileManager.default.fileExists(atPath: "\(work42SDKRoot)/Work42UI/Package.swift")

// Exactly what `work42 plugin build` passes swiftc, so a widget means the same thing in both builds.
let widgetSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .defaultIsolation(MainActor.self),
]

let sdkDependencies: [Target.Dependency] = [
    .product(name: "Work42UI", package: "Work42UI"),
    .product(name: "Work42PluginKit", package: "Work42PluginKit"),
]

var products: [Product] = []
var dependencies: [Package.Dependency] = []
var targets: [Target] = []

if hasSDK {
    products.append(.library(name: "Meet42Widgets", targets: ["Meet42Widgets"]))
    dependencies += [
        .package(name: "Work42UI", path: "\(work42SDKRoot)/Work42UI"),
        .package(name: "Work42PluginKit", path: "\(work42SDKRoot)/Work42PluginKit"),
    ]
    // The five widgets, in one module: the extension's sources minus its `@main`.
    targets.append(.target(
        name: "Meet42PluginWidgets",
        dependencies: sdkDependencies,
        path: "work42-plugin/extension/Sources",
        exclude: ["Extension.swift"],
        swiftSettings: widgetSettings
    ))
    // Meet42Widgets: widget id -> root view, the one entry point the iPad app (and anything else that hosts these
    // widgets without the plugin loader) calls.
    targets.append(.target(
        name: "Meet42Widgets",
        dependencies: sdkDependencies + [.target(name: "Meet42PluginWidgets")],
        path: "Sources/Meet42Widgets",
        swiftSettings: widgetSettings
    ))
    targets.append(.testTarget(
        name: "Meet42WidgetsTests",
        dependencies: ["Meet42Widgets", .target(name: "Meet42PluginWidgets")] + sdkDependencies,
        path: "Tests/Meet42WidgetsTests",
        swiftSettings: widgetSettings
    ))
}

let package = Package(
    name: "meet42",
    platforms: [.macOS(.v15), .iOS(.v26)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
