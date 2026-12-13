// swift-tools-version: 5.10
import PackageDescription
import Foundation

let compatibility = ProcessInfo.processInfo.environment["MX_COMPATIBILITY_ARCH"]
let minimum: SupportedPlatform = compatibility == "x86_64" ? .macOS("10.15.7")
    : compatibility == "arm64" ? .macOS(.v11) : .macOS(.v14)
let legacy = compatibility == "arm64" || compatibility == "x86_64"


let package = Package(
    name: "macos-x",
    platforms: [minimum],
    products: [.executable(name: "MacOSX", targets: ["MacOSX"]), .executable(name: "FileActionsWorker", targets: ["FileActionsWorker"])],
    dependencies: legacy ? [] : [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0")
    ],
    targets: [
        .target(name: "MenuBarVisibilityBridge", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
        .target(name: "MacOSXCore"),
        .executableTarget(name: "FileActionsWorker", dependencies: ["MacOSXCore"]),
        .executableTarget(
            name: "MacOSX",
            dependencies: ["MacOSXCore", "MenuBarVisibilityBridge"] + (legacy ? [] : [.product(name: "Sparkle", package: "Sparkle")]),
            // Historical proxy-drawer experiments remain for isolated regression
            // fixtures, but are not part of the native-menu-bar application.
            exclude: ["MenuBarShelf/MenuBarDrawer.swift", "MenuBarShelf/MenuBarDrawerInput.swift",
                      "MenuBarShelf/MenuBarCoveredInput.swift", "MenuBarShelf/MenuBarNativeInteraction.swift",
                      "MenuBarShelf/MenuBarLiveSession.swift", "MenuBarShelf/MenuBarLivePixels.swift",
                      "MenuBarShelf/MenuBarIconCapture.swift"] + (legacy ? ["Updates"] : []),
            swiftSettings: legacy ? [.define("MX_COMPAT")] : [],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "MacOSXCoreTests", dependencies: ["MacOSXCore"])
    ]
)
