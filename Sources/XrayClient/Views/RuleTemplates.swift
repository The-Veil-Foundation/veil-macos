import Foundation

// MARK: - Starting points

/// Rules people write over and over, pre-filled.
struct RuleTemplate: Identifiable, Sendable {
    var id: String { title }
    var title: String
    var rule: @Sendable () -> RoutingRule

    static let all: [RuleTemplate] = [
        RuleTemplate(title: "An app through a server") {
            RoutingRule(name: "App")
        },
        RuleTemplate(title: "Torrents direct") {
            RoutingRule(name: "Torrents", target: .direct,
                        processNames: ["Transmission", "qbittorrent", "deluge"])
        },
        RuleTemplate(title: "Streaming through the proxy") {
            RoutingRule(name: "Streaming", target: .proxy,
                        domains: ["geosite:netflix", "geosite:youtube",
                                  "geosite:disney", "geosite:spotify"])
        },
        RuleTemplate(title: "Block QUIC (force TLS)") {
            var rule = RoutingRule(name: "Block QUIC", target: .block, port: "443")
            rule.network = "udp"
            return rule
        },
        RuleTemplate(title: "LAN direct") {
            RoutingRule(name: "LAN direct", target: .direct,
                        ips: RoutingPreset.privateCIDRs)
        }
    ]
}

/// One-click service presets shown directly above the custom rules list so
/// everyday users can split popular services without hand-typing domains.
struct QuickRulePreset: Identifiable, Sendable {
    var id: String { ruleName }
    let label: String
    let ruleName: String
    let localized: Bool
    let makeRule: @Sendable () -> RoutingRule

    static let all: [QuickRulePreset] = [
        QuickRulePreset(label: "OpenAI + Claude + Gemini", ruleName: "AI (OpenAI, Claude, Gemini)", localized: false) {
            RoutingRule(
                name: "AI (OpenAI, Claude, Gemini)",
                target: .proxy,
                domains: [
                    "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
                    "anthropic.com", "claude.ai", "claudeusercontent.com",
                    "gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com"
                ]
            )
        },
        QuickRulePreset(label: "YouTube", ruleName: "YouTube", localized: false) {
            RoutingRule(
                name: "YouTube",
                target: .proxy,
                domains: ["youtube.com", "youtu.be", "googlevideo.com", "ytimg.com", "ggpht.com"]
            )
        },
        QuickRulePreset(label: "Discord", ruleName: "Discord", localized: false) {
            RoutingRule(
                name: "Discord",
                target: .proxy,
                domains: ["discord.com", "discord.gg", "discordapp.com", "discordapp.net", "discord.media"]
            )
        },
        QuickRulePreset(label: "Instagram", ruleName: "Instagram", localized: false) {
            RoutingRule(
                name: "Instagram",
                target: .proxy,
                domains: ["instagram.com", "cdninstagram.com"]
            )
        },
        QuickRulePreset(label: "Twitch", ruleName: "Twitch", localized: false) {
            RoutingRule(
                name: "Twitch",
                target: .proxy,
                domains: ["twitch.tv", "ttvnw.net", "jtvnw.net"]
            )
        },
        QuickRulePreset(label: "Telegram", ruleName: "Telegram", localized: false) {
            RoutingRule(
                name: "Telegram",
                target: .proxy,
                domains: ["telegram.org", "t.me", "tdesktop.com"],
                ips: [
                    "91.108.4.0/22", "91.108.8.0/22", "91.108.12.0/22",
                    "91.108.16.0/22", "91.108.20.0/22", "91.108.56.0/22",
                    "149.154.160.0/20"
                ]
            )
        },
        QuickRulePreset(label: "X / Twitter", ruleName: "X / Twitter", localized: false) {
            RoutingRule(
                name: "X / Twitter",
                target: .proxy,
                domains: ["x.com", "twitter.com", "twimg.com", "t.co"]
            )
        },
        QuickRulePreset(label: "Russian sites (Direct)", ruleName: "Russian sites (Direct)", localized: true) {
            RoutingRule(
                name: "Russian sites (Direct)",
                target: .direct,
                domains: ["geosite:category-ru", "ru", "xn--p1ai"],
                ips: ["geoip:ru"]
            )
        },
        QuickRulePreset(label: "Torrents (Direct)", ruleName: "Torrents (Direct)", localized: true) {
            var rule = RoutingRule(
                name: "Torrents (Direct)",
                target: .direct,
                processNames: ["Transmission", "qbittorrent", "deluge"]
            )
            rule.protocols = ["bittorrent"]
            return rule
        }
    ]
}
