// macOS-only: subprocess runner and error formatting for `networksetup` and
// network inspection utilities used by `SystemProxy`.
#if os(macOS)
import Foundation

extension SystemProxy {

    struct CommandResult: Equatable {
        let stdout: String
        let stderr: String
        let status: Int32
        let launchError: String?
    }

    static func formatFailure(args: [String], result: CommandResult) -> String {
        let cmd = (["networksetup"] + args).joined(separator: " ")
        if let launchError = result.launchError {
            return "\(cmd) failed to launch: \(launchError)"
        }
        // `networksetup` prints `** Error: ...` to stdout on some failures and stderr on others.
        let detail = [result.stderr, result.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
            .replacingOccurrences(of: "\n", with: " ")
        if detail.isEmpty {
            return "\(cmd) exited \(result.status)"
        }
        return "\(cmd) exited \(result.status): \(detail)"
    }

    static func runChecked(_ args: [String]) -> ProxyError? {
        let result = runDetailed(args)
        guard result.launchError == nil, result.status == 0 else {
            return ProxyError(message: formatFailure(args: args, result: result))
        }
        return nil
    }

    static func runDetailed(_ args: [String]) -> CommandResult {
        runProcess("/usr/sbin/networksetup", args: args)
    }

    static func runProcess(_ path: String, args: [String]) -> CommandResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return CommandResult(stdout: "", stderr: "", status: -1,
                                 launchError: error.localizedDescription)
        }
        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); outData = data; lock.unlock()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); errData = data; lock.unlock()
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()
        return CommandResult(
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? "",
            status: proc.terminationStatus,
            launchError: nil
        )
    }
}
#endif
