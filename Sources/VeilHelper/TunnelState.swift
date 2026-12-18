import Foundation
import VeilHelperKit

/// Only the child PID belongs to the helper. Veil Core journals the network.
struct TunnelState: Codable {
    let corePID: Int32

    static var fileURL: URL { URL(fileURLWithPath: VeilHelperInfo.statePath) }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let path = Self.fileURL.path
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            try? data.write(to: Self.fileURL, options: [.atomic])
        } else {
            fm.createFile(atPath: path, contents: data,
                          attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    static func load() -> TunnelState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(TunnelState.self, from: data)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
