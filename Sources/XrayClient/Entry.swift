import AppKit
import Foundation

/// `Veil mcp` serves the Model Context Protocol on stdio; anything else is the
/// app. Decided before AppKit starts, so the bridge never shows a Dock icon or
/// trips the single-window start-up of the real app.
@main
enum Entry {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "mcp" {
            MCPBridge.run()
        }
        // When launched as the Xcode unit-test host, skip SwiftUI/AppDelegate
        // startup so tests don't open windows, acquire the instance lock, or
        // touch the live control socket.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.run()
            return
        }
        XrayClientApp.main()
    }
}
