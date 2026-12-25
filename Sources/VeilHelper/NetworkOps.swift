import VeilHelperKit
import Foundation

/// Every network change the helper is able to make, as typed calls.
///
/// Each one runs a fixed absolute executable with an argument array — there is
/// no shell anywhere in the helper, so quoting, globbing and `$(…)` simply do
/// not exist as a class of bug.
enum NetworkOps {

    private static let route = "/sbin/route"
    /// True when the routing table sends ordinary internet traffic into
    /// `device` — the last thing a core does before the tunnel is actually
    /// usable, and the only honest answer to "is it up".
    ///
    /// Probed with a public address rather than the default route: Veil Core
    /// captures traffic with the two `/1` halves, which override `default`
    /// without replacing it, so `route -n get default` still names the
    /// physical interface while the tunnel is carrying everything.
    static func routesTrafficThrough(_ device: String) -> Bool {
        guard let output = run(route, ["-n", "get", "1.1.1.1"]).stdout else { return false }
        return RouteOutput.interface(in: output) == device
    }

    /// Every tunnel device currently on the machine.
    ///
    /// The core picks its own `utunN`, so "did the tunnel come up" is answered
    /// by watching for a device that was not there a moment ago.
    static func tunnelDevices() -> Set<String> {
        // Read the interface list directly: this is polled while the core
        // starts, and forking `ifconfig` every 50 ms to answer it would cost
        // more than the wait it is shortening.
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return [] }
        defer { freeifaddrs(addresses) }
        var found: Set<String> = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let name = String(cString: entry.pointee.ifa_name)
            if name.hasPrefix("utun") { found.insert(name) }
        }
        return found
    }

    // MARK: - Process plumbing

    struct Output {
        var status: Int32
        var stdout: String?
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Output(status: -1, stdout: nil)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus,
                      stdout: String(data: data, encoding: .utf8))
    }
}
