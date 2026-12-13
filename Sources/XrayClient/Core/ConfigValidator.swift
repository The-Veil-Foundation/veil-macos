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

    /// Veil Core 0.1.0 has no check command. Load the profile without a TUN
    /// or proxy listeners. Its authenticated loopback API only starts after
    /// the engine has successfully built the active profile.
    static func checkProfile(_ profile: [String: Any]) async -> Outcome {
        guard let active = profile["active"] as? String else { return .unavailable }
        guard let binary = CoreBinary.locate("veil-core"),
              let port = PortAllocator.free(count: 1, from: Int.random(in: 30_000...49_000)).first
        else { return .unavailable }

        let secret = UUID().uuidString
        let client = ControlAPIClient(port: port, secret: secret)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("veil-check-\(UUID())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("config.json")
            let log = directory.appendingPathComponent("stderr")
            var config = profile.filter { ["active", "profiles", "options"].contains($0.key) }
            config["control"] = ["listen": "127.0.0.1:\(port)", "secret": secret]
            let data = try JSONSerialization.data(withJSONObject: config)
            guard SecureFile.write(data, to: file), SecureFile.write(Data(), to: log) else {
                return .unavailable
            }
            let errors = try FileHandle(forWritingTo: log)
            defer { try? errors.close() }
            let process = Process()
            process.executableURL = binary
            process.arguments = ["run", "-c", file.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            defer {
                if process.isRunning {
                    process.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                }
            }

            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while process.isRunning, ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if let tag = try? await client.selected(in: ProfileTags.defaultSelector) {
                    return tag == active ? .ok : .unavailable
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            guard !process.isRunning else { return .unavailable }
            let message = try String(contentsOf: log, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? .unavailable : .failed(message)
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
