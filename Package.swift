// swift-tools-version: 6.0
import Foundation
import PackageDescription

var clientResources: [Resource] = [
    .process("Resources/Localizations")
]
if FileManager.default.fileExists(atPath: "Sources/XrayClient/Resources/veil-core") {
    clientResources.append(.copy("Resources/veil-core"))
}

let package = Package(
    name: "XrayClient",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // Protocol and validation shared by the app and the privileged helper.
        // Kept tiny on purpose: it is the only code that exists on both sides
        // of the privilege boundary.
        .target(
            name: "VeilHelperKit",
            path: "Sources/VeilHelperKit"
        ),
        // Snapshot & command types shared between Veil.app and the macOS
        // Desktop WidgetKit extension.
        .target(
            name: "VeilWidgetShared",
            path: "Sources/VeilWidgetShared"
        ),
        // The privileged helper itself — a launchd daemon that runs as root and
        // accepts a fixed set of typed commands from the app.
        .executableTarget(
            name: "VeilHelper",
            dependencies: ["VeilHelperKit"],
            path: "Sources/VeilHelper"
        ),
        // macOS Desktop WidgetKit extension packaged into
        // Veil.app/Contents/PlugIns/VeilWidgets.appex.
        .executableTarget(
            name: "VeilWidgets",
            dependencies: ["VeilWidgetShared"],
            path: "Sources/VeilWidgets",
            swiftSettings: [
                .unsafeFlags(["-application-extension"])
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        ),
        .executableTarget(
            name: "XrayClient",
            dependencies: ["VeilHelperKit", "VeilWidgetShared"],
            path: "Sources/XrayClient",
            // Legacy xray/sing-box binaries are no longer bundled on macOS
            // (veil-core handles all protocols natively). tun2socks runs inside
            // the privileged helper if present, not the app bundle.
            exclude: ["Resources/tun2socks", "Resources/xray", "Resources/sing-box"].filter {
                FileManager.default.fileExists(atPath: "Sources/XrayClient/\($0)")
            },
            resources: clientResources
        ),
        .testTarget(
            name: "XrayClientTests",
            dependencies: ["XrayClient", "VeilHelperKit", "VeilWidgetShared"],
            path: "Tests/XrayClientTests"
        )
    ]
)
