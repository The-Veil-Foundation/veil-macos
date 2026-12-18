import Foundation

/// Names and paths shared by the app and the privileged helper.
public enum VeilHelperInfo {

    /// Mach service the daemon advertises and the app connects to.
    public static let machServiceName = "org.veil.app.helper"

    /// Bumped whenever the protocol changes. The app refuses to talk to a
    /// helper that does not match and asks the user to reinstall it.
    public static let protocolVersion = 12

    /// Root-owned directory for the helper, core, client requirement and state.
    public static let installDirectory = "/Library/Application Support/Veil/helper"

    /// Code-signing requirement the connecting app must satisfy. Written by the
    /// installer; if it is missing the helper accepts nobody.
    public static var clientRequirementPath: String {
        installDirectory + "/client.requirement"
    }

    public static var veilCorePath: String { installDirectory + "/veil-core" }

    /// Where the helper writes the configuration it was handed. The app sends
    /// bytes, never a path, so there is nothing for a caller to redirect.
    public static var coreConfigPath: String { installDirectory + "/core.json" }

    /// Only the root-owned core writes its recovery snapshot here.
    public static var coreWorkingDirectory: String { installDirectory + "/core" }
    public static var recoveryPath: String { coreWorkingDirectory + "/network.json" }

    public static var coreLogPath: String { installDirectory + "/core.log" }
    public static var statePath: String { installDirectory + "/tunnel-state.json" }
    /// LaunchDaemon plist installed by `Scripts/install-daemon.sh`.
    public static var launchDaemonPath: String {
        "/Library/LaunchDaemons/\(machServiceName).plist"
    }
}

/// What the helper is allowed to do, spelled out.
///
/// The old design handed root a shell script plus a string; this one takes
/// nothing but validated values. There is no argument that names a binary, a
/// path or a command, so there is nothing for a caller to redirect.
@objc public protocol VeilHelperProtocol {

    /// Protocol version the installed helper implements.
    func helperVersion(reply: @escaping (Int) -> Void)

    /// Runs the bundled Veil Core as root with a validated profile.
    /// The configuration crosses as bytes. The helper validates it, pins every
    /// path it contains to its own directory and writes it out itself, so no
    /// filename from the app is ever opened by root.
    func startCore(config: Data, reply: @escaping (String?) -> Void)

    /// Replaces the running core's configuration. Same validation as
    /// `startCore`; restarts the core in place.
    func reloadCore(config: Data, reply: @escaping (String?) -> Void)

    /// Stops the core and removes the interface it created.
    func stopCore(reply: @escaping (String?) -> Void)

    /// Encoded CoreLogSnapshot for incremental reads of the root-owned file.
    func coreLogSnapshot(reply: @escaping (Data?) -> Void)

    /// Kept for status checks and diagnostics against older helpers.
    func coreStatus(reply: @escaping (Bool, String?) -> Void)
}
