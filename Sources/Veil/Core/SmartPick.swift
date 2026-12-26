import Foundation

/// Shared selection heuristics for Smart Pick and Auto-Failover (parity with Veil Android).
enum SmartPick {
    /// Returns ordered failover candidates when the active node starts failing:
    /// prioritizes nodes in the same subscription, pinned nodes, and lowest ping.
    static func failoverCandidates(excluding failedID: UUID,
                                   servers: [ProxyConfig],
                                   annotations: [UUID: NodeAnnotation],
                                   pings: [UUID: Int],
                                   activeSubscriptionID: UUID? = nil,
                                   subscriptionForServer: (UUID) -> UUID? = { _ in nil },
                                   limit: Int = 6) -> [ProxyConfig] {
        let eligible = servers.filter { server in
            guard server.id != failedID, server.hasEndpoint else { return false }
            if annotations[server.id]?.hidden == true { return false }
            return VeilCoreProfileBuilder.supports(server)
        }
        return eligible.sorted { a, b in
            let aSameSub = activeSubscriptionID != nil && subscriptionForServer(a.id) == activeSubscriptionID
            let bSameSub = activeSubscriptionID != nil && subscriptionForServer(b.id) == activeSubscriptionID
            if aSameSub != bSameSub { return aSameSub }

            let aPinned = annotations[a.id]?.pinned == true
            let bPinned = annotations[b.id]?.pinned == true
            if aPinned != bPinned { return aPinned }

            let aPing = pings[a.id] ?? Int.max
            let bPing = pings[b.id] ?? Int.max
            if aPing != bPing { return aPing < bPing }

            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }.prefix(limit).map { $0 }
    }

    /// Ranks reachable nodes by latency for Smart Pick.
    static func fastestCandidates(servers: [ProxyConfig],
                                  annotations: [UUID: NodeAnnotation],
                                  pings: [UUID: Int],
                                  limit: Int = 3) -> [ProxyConfig] {
        servers
            .filter { server in
                guard server.hasEndpoint, annotations[server.id]?.hidden != true else { return false }
                guard let ms = pings[server.id], ms > 0 else { return false }
                return VeilCoreProfileBuilder.supports(server)
            }
            .sorted { (pings[$0.id] ?? Int.max) < (pings[$1.id] ?? Int.max) }
            .prefix(limit)
            .map { $0 }
    }
}
