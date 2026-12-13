import Foundation

/// Reading the `route -n get <host>` output.
///
/// Shared with the helper rather than living inside it so the tunnel-readiness
/// check — "is this device actually carrying traffic yet" — can be tested
/// without a tunnel.
public enum RouteOutput {

    /// The interface the route to a host goes out of, or nil when the output
    /// carries no `interface:` line.
    public static func interface(in output: String) -> String? {
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            guard key == "interface" else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}