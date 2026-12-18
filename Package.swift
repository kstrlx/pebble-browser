// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PebbleBrowser",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "PebbleBrowser",
            path: "Sources/PebbleBrowser",
            linkerSettings: [.linkedFramework("WebKit"), .linkedFramework("AppKit")]
        )
    ],
    swiftLanguageModes: [.v5]
)
