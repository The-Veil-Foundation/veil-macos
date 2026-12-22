import XCTest
@testable import Veil

/// The list is where every arrangement the user asked for shows up: grouping by
/// something other than the subscription, pinning, hiding, manual order, tag
/// filters. All of it is decided here, by a pure function, so the rules can be
/// tested without SwiftUI and the keyboard navigation cannot drift away from
/// what is drawn.
final class ServerListBuilderTests: XCTestCase {

    @MainActor
    func testListCommandsOnlyTargetAVisibleSelection() {
        let alpha = node(named: "Alpha")
        let beta = node(named: "Beta")
        let group = node(named: "Fastest")
        var source = ListSource(id: UUID(), name: "Panel", groupRows: [group], servers: [alpha, beta])
        func target(_ id: UUID?, search: String = "") -> UUID? {
            let sections = ServerListBuilder.sections(sources: [source], annotations: [:],
                                                       grouping: .subscription, filter: ListFilter(search: search))
            return ServerListView.selectedRow(in: sections, id: id)?.id
        }

        XCTAssertNil(target(nil))
        XCTAssertEqual(target(alpha.id), alpha.id)
        XCTAssertNil(target(alpha.id, search: "Beta"))
        XCTAssertNil(target(alpha.id, search: "Omega"))
        XCTAssertEqual(target(beta.id, search: "Beta"), beta.id)
        XCTAssertEqual(target(group.id), group.id)
        source.isCollapsed = true
        XCTAssertNil(target(group.id))
        XCTAssertNil(target(beta.id))
    }

    @MainActor
    func testFilterOptionsFollowEditsAndRepeatedSelections() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ServerStore(fileURL: directory.appendingPathComponent("store.json"))
        defer {
            store.flushPendingSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let nodes = (0..<1000).map { index in
            ProxyConfig(name: index.isMultiple(of: 2) ? "NL Premium \(index)" : "DE Basic \(index)",
                        proto: .vless, address: "node.example", port: 443)
        }
        store.settings.autoTags = true
        store.addManualServers(nodes)
        XCTAssertEqual(Set(store.filterCountries), ["DE", "NL"])
        XCTAssertTrue(store.allTags.contains("premium"))
        for index in 0..<12 {
            var filter = ListFilter()
            filter.countries = index.isMultiple(of: 2) ? ["NL"] : ["DE"]
            filter.tags = index.isMultiple(of: 2) ? ["premium"] : ["basic"]
            XCTAssertTrue(store.allTags.contains(filter.tags[0]))
            XCTAssertTrue(store.filterCountries.contains(filter.countries[0]))
            XCTAssertEqual(store.listSections(filter: filter).first?.servers.count, 500)
        }
        store.annotate(nodes[0].id) { $0.tags = ["Personal"] }
        XCTAssertTrue(store.allTags.contains("Personal"))
        store.addManualServer(ProxyConfig(name: "FR", proto: .vless, address: "fr.example", port: 443))
        XCTAssertTrue(store.filterCountries.contains("FR"))
        store.settings.autoTags = false
        XCTAssertEqual(store.allTags, ["Personal"])
        XCTAssertTrue(store.filterCountries.isEmpty)
    }

    func testMeasuredCountryOverridesTheLabelForGroupingAndFiltering() {
        let server = node(named: "NL Premium")
        let source = ListSource(id: UUID(), name: "Panel", servers: [server])
        var filter = ListFilter()
        filter.exitCountries = [server.id: "DE"]
        filter.countries = ["DE"]
        let sections = ServerListBuilder.sections(sources: [source], annotations: [:], grouping: .country, filter: filter)
        XCTAssertEqual(sections.first?.servers.first?.id, server.id)
        XCTAssertEqual(sections.first?.title, NodeFacets.countryName(for: "DE"))
    }

    func testNoticesKeepManualLabelsWithoutAdvertisingAProtocol() {
        var notice = node(named: "Traffic remaining")
        notice.address = "0.0.0.0"
        let tags = AutoTags.all(for: notice, annotation: NodeAnnotation(tags: ["Info"]), derived: true)
        XCTAssertEqual(tags, ["Info"])
        let server = node(named: "NL")
        let panel = ListSource(id: UUID(), name: "Panel", servers: [notice, server])
        let sections = build(sources: [panel], grouping: .protocolType)
        XCTAssertEqual(sections.map(\.title), ["VLESS", "Other"])
        XCTAssertEqual(sections.map(\.servers), [[server], [notice]])
    }

    // MARK: - Grouping

    func testBySubscriptionThereIsOneSectionPerSource() {
        let sections = build(sources: [source("Panel A", ["NL-01"]),
                                       source("Panel B", ["DE-01"])],
                             grouping: .subscription)

        XCTAssertEqual(sections.map(\.title), ["Panel A", "Panel B"])
        XCTAssertEqual(sections[0].servers.map(\.name), ["NL-01"])
    }

    func testACollapsedSourceKeepsItsRowsButSaysItIsCollapsed() {
        var collapsed = source("Panel A", ["NL-01"])
        collapsed.isCollapsed = true
        let sections = build(sources: [collapsed], grouping: .subscription)

        XCTAssertTrue(sections[0].isCollapsed)
        XCTAssertEqual(sections[0].servers.count, 1,
                       "collapse is a display state, not a filter")
    }

    func testByCountryTheSourcesAreMergedIntoOneListPerPlace() {
        let sections = build(sources: [source("Panel A", ["NL-01", "DE-01"]),
                                       source("Panel B", ["🇳🇱 Amsterdam"])],
                             grouping: .country)

        XCTAssertEqual(sections.map(\.title), ["Germany", "Netherlands"])
        XCTAssertEqual(sections.first { $0.title == "Netherlands" }?.servers.count, 2)
    }

    func testANodeWithNoCountryLandsInOtherAtTheEnd() {
        let sections = build(sources: [source("Panel A", ["NL-01", "Fast Server"])],
                             grouping: .country)

        XCTAssertEqual(sections.map(\.title), ["Netherlands", "Other"])
        XCTAssertEqual(sections.last?.servers.map(\.name), ["Fast Server"])
    }

    func testByTagTheSectionsAreTheUsersOwnLabels() {
        let source = source("Panel A", ["NL-01", "DE-01"])
        var annotations: [UUID: NodeAnnotation] = [:]
        annotations[source.servers[0].id] = NodeAnnotation(tags: ["work", "fast"])

        let sections = build(sources: [source], annotations: annotations, grouping: .tag)
        let titles = sections.map(\.title)

        XCTAssertEqual(titles, ["fast", "work", "Other"],
                       "with derived tags off these are only what the user wrote")
        XCTAssertEqual(sections.first { $0.title == "work" }?.servers.map(\.name),
                       ["NL-01"],
                       "a node with several tags appears under each of them")
        XCTAssertEqual(sections.last?.servers.map(\.name), ["DE-01"],
                       "an unlabelled node has to stay reachable")
    }

    func testWithDerivedTagsOnTheSectionsAlsoHoldWhatTheNamesSay() {
        let source = source("Panel A", ["NL Premium", "DE-01"])
        var annotations: [UUID: NodeAnnotation] = [:]
        annotations[source.servers[0].id] = NodeAnnotation(tags: ["work"])

        let sections = build(sources: [source], annotations: annotations,
                             grouping: .tag, autoTags: true)
        let titles = sections.map(\.title)

        XCTAssertTrue(titles.contains("work"), "got \(titles)")
        XCTAssertTrue(titles.contains("premium"),
                      "a useful word read out of the name is a tag like any other")
        XCTAssertTrue(titles.contains("Other"),
                      "a node with nothing said about it stays reachable")
    }

    func testWithNoGroupingEverythingIsOneList() {
        let sections = build(sources: [source("Panel A", ["NL-01"]),
                                       source("Panel B", ["DE-01"])],
                             grouping: .none)

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].servers.map(\.name), ["NL-01", "DE-01"])
    }

    // MARK: - Order

    func testPinnedRowsComeFirst() {
        let source = source("Panel A", ["A", "B", "C"])
        let annotations = [source.servers[2].id: NodeAnnotation(pinned: true)]

        let sections = build(sources: [source], annotations: annotations,
                             grouping: .subscription)

        XCTAssertEqual(sections[0].servers.map(\.name), ["C", "A", "B"])
    }

    func testAManualOrderOverridesTheOrderTheSourceSent() {
        let source = source("Panel A", ["A", "B", "C"])
        let annotations = [source.servers[0].id: NodeAnnotation(sortIndex: 2),
                           source.servers[1].id: NodeAnnotation(sortIndex: 1)]

        let sections = build(sources: [source], annotations: annotations,
                             grouping: .subscription)

        XCTAssertEqual(sections[0].servers.map(\.name), ["B", "A", "C"],
                       "nodes the user never moved keep the source's order, behind those they did")
    }

    func testThePingSortOrdersByLatency() {
        let source = source("Panel A", ["A", "B"])
        let slow = source.servers[0].id
        var filter = ListFilter()
        filter.sortByPing = true
        filter.latency = { $0 == slow ? 300 : 40 }

        let sections = build(sources: [source], grouping: .subscription, filter: filter)

        XCTAssertEqual(sections[0].servers.map(\.name), ["B", "A"])
    }

    func testAnUnreachableNodeSortsLastRatherThanFirst() {
        let source = source("Panel A", ["A", "B"])
        let untested = source.servers[0].id
        var filter = ListFilter()
        filter.sortByPing = true
        filter.latency = { $0 == untested ? nil : 40 }

        let sections = build(sources: [source], grouping: .subscription, filter: filter)

        XCTAssertEqual(sections[0].servers.map(\.name), ["B", "A"])
    }

    // MARK: - Hiding and filtering

    func testAHiddenNodeIsCountedNotDrawn() {
        let source = source("Panel A", ["A", "B"])
        let annotations = [source.servers[0].id: NodeAnnotation(hidden: true)]

        let sections = build(sources: [source], annotations: annotations,
                             grouping: .subscription)

        XCTAssertEqual(sections[0].servers.map(\.name), ["B"])
        XCTAssertEqual(sections[0].hiddenCount, 1)
    }

    func testHiddenNodesComeBackWhenAsked() {
        let source = source("Panel A", ["A", "B"])
        let annotations = [source.servers[0].id: NodeAnnotation(hidden: true)]
        var filter = ListFilter()
        filter.showHidden = true

        let sections = build(sources: [source], annotations: annotations,
                             grouping: .subscription, filter: filter)

        XCTAssertEqual(sections[0].servers.count, 2)
    }

    func testSearchMatchesTheNameAndTheAddress() {
        var source = source("Panel A", ["NL-01", "DE-01"])
        source.servers[1].address = "berlin.example.com"
        var filter = ListFilter()

        filter.search = "nl"
        XCTAssertEqual(build(sources: [source], grouping: .none, filter: filter)
            .first?.servers.map(\.name), ["NL-01"])

        filter.search = "berlin"
        XCTAssertEqual(build(sources: [source], grouping: .none, filter: filter)
            .first?.servers.map(\.name), ["DE-01"])
    }

    func testTagFiltersAreOrWithinAKindAndAndAcrossKinds() {
        let source = source("Panel A", ["NL-01", "DE-01", "US-01"])
        var annotations: [UUID: NodeAnnotation] = [:]
        annotations[source.servers[0].id] = NodeAnnotation(tags: ["work"])
        annotations[source.servers[2].id] = NodeAnnotation(tags: ["work"])

        var filter = ListFilter()
        filter.countries = ["NL", "DE"]
        XCTAssertEqual(names(build(sources: [source], annotations: annotations,
                                   grouping: .none, filter: filter)),
                       ["NL-01", "DE-01"])

        filter.tags = ["work"]
        XCTAssertEqual(names(build(sources: [source], annotations: annotations,
                                   grouping: .none, filter: filter)),
                       ["NL-01"],
                       "a country filter and a tag filter narrow each other")
    }

    func testTheAliveFilterDropsWhatNeverAnswered() {
        let source = source("Panel A", ["A", "B"])
        let dead = source.servers[0].id
        var filter = ListFilter()
        filter.aliveOnly = true
        filter.latency = { $0 == dead ? nil : 40 }

        XCTAssertEqual(names(build(sources: [source], grouping: .none, filter: filter)), ["B"])
    }

    func testASectionEmptiedByAFilterDisappearsButAnEmptySourceDoesNot() {
        let empty = source("Panel B", [])
        var filter = ListFilter()
        filter.search = "nothing matches this"

        let filtered = build(sources: [source("Panel A", ["NL-01"]), empty],
                             grouping: .subscription, filter: filter)
        XCTAssertTrue(filtered.isEmpty)

        let unfiltered = build(sources: [empty], grouping: .subscription)
        XCTAssertEqual(unfiltered.map(\.title), ["Panel B"],
                       "a subscription with nothing in it is still a subscription")
    }

    // MARK: - Annotations on a row

    func testANameOverrideIsWhatTheListShows() {
        let source = source("Panel A", ["NL-01"])
        let id = source.servers[0].id
        let annotations = [id: NodeAnnotation(nameOverride: "Home")]

        let sections = build(sources: [source], annotations: annotations, grouping: .none)

        XCTAssertEqual(sections[0].servers[0].name, "Home")
        XCTAssertEqual(sections[0].servers[0].id, id, "renaming is not a new node")
    }

    func testAGroupRowIsListedAboveTheNodes() {
        var source = source("Panel A", ["NL-01"])
        source.groupRows = [node(named: "auto")]

        let sections = build(sources: [source], grouping: .subscription)

        XCTAssertEqual(sections[0].groups.map(\.name), ["auto"])
        XCTAssertEqual(sections[0].servers.map(\.name), ["NL-01"])
    }

    // MARK: - Helpers

    private func build(sources: [ListSource],
                       annotations: [UUID: NodeAnnotation] = [:],
                       grouping: ListGrouping,
                       filter: ListFilter = ListFilter(),
                       autoTags: Bool = false) -> [ListSection] {
        ServerListBuilder.sections(sources: sources, annotations: annotations,
                                   grouping: grouping, filter: filter,
                                   autoTags: autoTags,
                                   locale: Locale(identifier: "en_US"))
    }

    private func names(_ sections: [ListSection]) -> [String] {
        sections.flatMap { $0.servers.map(\.name) }
    }

    private func source(_ name: String, _ servers: [String]) -> ListSource {
        ListSource(id: UUID(), name: name, isCollapsed: false,
                   groupRows: [], servers: servers.map(node(named:)))
    }

    private func node(named name: String) -> ProxyConfig {
        var node = ProxyConfig(name: name, proto: .vless, address: "1.2.3.4", port: 443)
        node.uuid = UUID().uuidString
        return node
    }
}
