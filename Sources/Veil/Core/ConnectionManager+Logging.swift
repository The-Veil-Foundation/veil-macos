#if os(macOS)
import Foundation
import VeilHelperKit

extension ConnectionManager {

    // MARK: - Core log (TUN mode)

    /// Read the privileged core log only while the log pane is visible.
    func updateCoreLogPump() {
        let wanted = !awaitingLogBoundary && logViewers > 0 && activeMode == .tun
            && state == .connected
        if wanted {
            startCoreLogPump()
        } else {
            // Keep the cursor while paused, so reopening the
            // pane prints only what is new.
            coreLogTask?.cancel()
            coreLogTask = nil
        }
    }

    /// A log pane appeared or went away.
    func setLogVisible(_ visible: Bool) {
        logViewers = max(0, logViewers + (visible ? 1 : -1))
        updateCoreLogPump()
    }

    private func startCoreLogPump() {
        // A server switch restarts the core but keeps the same log; leaving the
        // existing pump alone is what stops the last few lines being reprinted.
        guard coreLogTask == nil else { return }
        let core = nativeCore
        coreLogTask = Task { [weak self] in
            while !Task.isCancelled {
                let generation = self?.logClearGeneration
                let snapshot = await Task.detached(priority: .utility) { core.snapshot(false) }.value
                guard !Task.isCancelled else { return }
                if let self, self.activeMode == .tun, self.logClearGeneration == generation,
                   let snapshot {
                    self.emitCoreLog(snapshot)
                }
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(500))
            }
        }
    }

    func stopCoreLogPump() {
        coreLogTask?.cancel()
        coreLogTask = nil
    }

    func emitCoreLog(_ snapshot: CoreLogSnapshot) {
        guard !awaitingLogBoundary else { return }
        if needsLogBaseline {
            // The helper was unavailable at Clear. Do not treat its entire
            // history as new output when it returns.
            logCursor = snapshot.cursor
            needsLogBaseline = false
            return
        }
        if let logCursor, logCursor.file == snapshot.cursor.file,
           snapshot.cursor.offset <= logCursor.offset { return }
        for line in snapshot.lines(after: logCursor) { appendLog("[core] \(line)\n") }
        logCursor = snapshot.cursor
    }

    // MARK: - Logs

    /// Clears the in-memory log buffer, lifecycle events, and saved failure
    /// snapshot (does not affect the running core or `system-proxy.json`).
    func clearLogs() {
        logs = ""
        pendingLog = ""
        lifecycleEvents = []
        droppedLifecycleEvents = 0
        lastFailure = nil
        dismissedFailureID = nil
        logFlushTask?.cancel()
        logFlushTask = nil
        logClearGeneration &+= 1
        guard mode == .tun || activeMode == .tun || logCursor != nil else { return }
        // Order the boundary before a reconnect requested immediately after Clear.
        // Ignore earlier reads, even if a slow XPC response arrives out of order.
        awaitingLogBoundary = true
        stopCoreLogPump()
        let checkVersion = !tunActive
        let core = nativeCore
        let generation = logClearGeneration
        Self.enqueueTransport({ core.snapshot(checkVersion)?.cursor }) { [weak self] cursor in
            guard let self, self.logClearGeneration == generation else { return }
            // An older cursor cannot cover output written since the last poll.
            self.logCursor = cursor
            self.needsLogBaseline = cursor == nil
            self.awaitingLogBoundary = false
            self.updateCoreLogPump()
        }
    }

    /// Formats a structured Veil event, appends it to the bounded lifecycle
    /// ring buffer, mirrors a redacted copy to `os.Logger`, and writes it to
    /// the UI log buffer.
    func logEvent(_ level: AppLog.Level,
                  component: AppLog.Component,
                  _ message: String,
                  fields: [(String, String)] = [],
                  attempt: UUID? = nil) {
        var allFields = fields
        if let attempt {
            allFields.insert(("attempt", AppLog.shortID(attempt)), at: 0)
        }
        let line = AppLog.format(level, component: component, message, fields: allFields)
        recordLifecycleEvent(line)
        AppLog.mirrorToSystemLog(level, component: component, message: message, fields: allFields)
        appendLog(line)
    }

    func trailingLines(limit: Int) -> [String] {
        let combined = (logs + pendingLog).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty, limit > 0 else { return [] }
        return combined.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(limit)
            .map(String.init)
    }

    private func recordLifecycleEvent(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return }
        lifecycleEvents.append(trimmed)
        if lifecycleEvents.count > Self.maxLifecycleEvents {
            let overflow = lifecycleEvents.count - Self.maxLifecycleEvents
            lifecycleEvents.removeFirst(overflow)
            droppedLifecycleEvents += overflow
        }
    }

    /// Appends a line to the log the UI shows. Anything that runs alongside
    /// the tunnel — the bridges, the control API — reports through here, so
    /// there is one place to look when something misbehaves.
    func appendLog(_ text: String) {
        // A misbehaving core can emit thousands of lines a second. Appending
        // each one straight to `logs` republishes the view that many times and
        // wedges the UI, so lines are collected and flushed five times a
        // second, and a burst is summarised rather than kept.
        pendingLog += ConnectionManager.withoutANSI(text)
        // `utf8.count` is constant time on a native string; `count` walks every
        // grapheme, and this runs once per line the core prints.
        if pendingLog.utf8.count > Self.maxPendingLogBytes {
            let dropped = pendingLog.utf8.count - Self.trimmedPendingLogBytes
            let marker = AppLog.format(.warn, component: .core, "core output burst truncated",
                                       fields: [("dropped_bytes", String(dropped))])
            recordLifecycleEvent(marker)
            pendingLog = marker + ConnectionManager.tail(of: pendingLog, bytes: Self.trimmedPendingLogBytes)
        }
        guard logFlushTask == nil else { return }
        logFlushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            self?.flushLog()
        }
    }

    /// Moves whatever the cores printed since the last flush into `logs`.
    /// The same text with terminal colour codes removed.
    ///
    /// sing-box colours its output whether or not anything is attached to a
    /// terminal, and it has no option to stop — the log window is not a
    /// terminal, so the escapes arrive as `[31m` littered through every line.
    nonisolated static func withoutANSI(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var rest = Substring(text)
        while let escape = rest.firstIndex(of: "\u{1B}") {
            out += rest[rest.startIndex..<escape]
            rest = rest[rest.index(after: escape)...]
            guard rest.first == "[" else { continue }
            // CSI: parameter bytes, then one final byte in @ through ~.
            guard let final = rest.dropFirst().firstIndex(where: {
                ("\u{40}"..."\u{7E}").contains($0)
            }) else { return out + rest }
            rest = rest[rest.index(after: final)...]
        }
        return out + rest
    }

    private func flushLog() {
        logFlushTask = nil
        guard !pendingLog.isEmpty else { return }
        var next = logs + pendingLog
        pendingLog = ""
        if next.utf8.count > Self.maxLogBytes {
            next = ConnectionManager.tail(of: next, bytes: Self.trimmedLogBytes)
        }
        logs = next
    }

    /// Roughly the last `bytes` of `text`, starting at a line boundary so the
    /// pane never opens on half a line.
    nonisolated static func tail(of text: String, bytes: Int) -> String {
        let utf8 = text.utf8
        guard utf8.count > bytes else { return text }
        var start = utf8.index(utf8.endIndex, offsetBy: -bytes)
        if let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) {
            start = utf8.index(after: newline)
        } else {
            // No newline in reach: step past the continuation bytes of a
            // character the cut landed inside.
            while start < utf8.endIndex, utf8[start] & 0xC0 == 0x80 {
                start = utf8.index(after: start)
            }
        }
        return String(decoding: utf8[start...], as: UTF8.self)
    }
}
#endif
