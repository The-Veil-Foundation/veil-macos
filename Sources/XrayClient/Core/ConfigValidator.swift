import Foundation

/// Checks the same profile that the macOS client sends to Veil Core.
enum ConfigValidator {
    enum Outcome: Equatable {
        case ok
        case failed(String)
        case unavailable
    }

    #if os(macOS)
    static func check(_ server: ProxyConfig) async -> Outcome {
        if let missing = missingCredential(server) { return .failed(missing) }
        guard !server.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...65535).contains(server.port) else {
            return .failed("This node needs an address and a port between 1 and 65535.")
        }
        let profile = VeilCoreProfileBuilder.buildRunConfig(
            active: server, allServers: [server], settings: AppSettings(),
            ports: InboundPorts(socks: 0, http: 0), includeTun: false,
            controlPort: 0, controlSecret: "")
        return await checkProfile(profile)
    }

    /// Validates a `veil-core` run config using `veil-core check -c`, without
    /// opening TUN devices or binding local sockets.
    static func checkProfile(_ profile: [String: Any]) async -> Outcome {
        guard let binary = CoreBinary.locate("veil-core") else { return .unavailable }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-check-\(UUID())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("config.json")
            let data = try JSONSerialization.data(withJSONObject: profile)
            guard SecureFile.write(data, to: file) else { return .unavailable }

            let checkResult: (status: Int32, stderr: String) = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    let errPipe = Pipe()
                    process.executableURL = binary
                    process.arguments = ["check", "-c", file.path]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = errPipe
                    do {
                        try process.run()
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        process.waitUntilExit()
                        let errText = String(data: errData, encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        cont.resume(returning: (process.terminationStatus, errText))
                    } catch {
                        cont.resume(returning: (-1, error.localizedDescription))
                    }
                }
            }

            try Task.checkCancellation()

            if checkResult.status == 0 {
                return .ok
            }
            return checkResult.stderr.isEmpty ? .unavailable : .failed(checkResult.stderr)
        } catch is CancellationError {
            return .unavailable
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    #endif

    /// The credential this protocol cannot connect without, when it is absent.
    static func missingCredential(_ server: ProxyConfig) -> String? {
        func blank(_ value: String?) -> Bool {
            (value ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }
        switch server.proto {
        case .vless, .vmess:
            return blank(server.uuid) ? "This node has no UUID." : nil
        case .trojan, .shadowsocks, .hysteria2, .anytls:
            return blank(server.password) ? "This node has no password." : nil
        case .tuic:
            if blank(server.uuid) { return "This node has no UUID." }
            return blank(server.password) ? "This node has no password." : nil
        case .wireguard:
            if blank(server.privateKey) { return "This node has no private key." }
            return blank(server.peerPublicKey) ? "This node has no peer public key." : nil
        case .socks, .http:
            return nil
        }
    }
}
