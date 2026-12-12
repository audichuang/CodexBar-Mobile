import CodexBarSync
import Foundation
import Testing
@testable import CodexBarMobile

/// Fork: the widget account choice crosses four layers (catalogue record,
/// summary id, App Intent entity, configuration adapter). Each layer has its
/// own tests; this suite follows one key through all of them so a change to
/// the key format in any single layer fails here.
@MainActor
@Suite("Widget account key round trip")
struct WidgetAccountRoundTripTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Two claude accounts with emails, one claude account without an email
    /// (key `_`, labelled by the Mac) and a single-account codex provider.
    private var providers: [ProviderUsageSnapshot] {
        func claude(_ email: String?, label: String?) -> ProviderUsageSnapshot {
            ProviderUsageSnapshot(
                providerID: "claude",
                providerName: "Claude",
                primary: nil,
                secondary: nil,
                accountEmail: email,
                loginMethod: nil,
                statusMessage: nil,
                isError: false,
                lastUpdated: self.now,
                accountLabel: label)
        }
        return [
            claude("work@example.com", label: "Work"),
            claude("home@example.com", label: nil),
            claude(nil, label: "Keychain"),
        ] + TestFixtures.multiAccountProviders(id: "codex", emails: ["solo@example.com"], lastUpdated: self.now)
    }

    private var snapshot: CodexBarWidgetSnapshot {
        CodexBarWidgetSnapshotBuilder.makeSnapshot(
            from: [SyncedUsageSnapshot(
                providers: self.providers, syncTimestamp: self.now, deviceName: "Fixture Mac", deviceID: "fixture")],
            now: self.now)
    }

    private var catalogue: [WidgetProviderRecord] {
        WidgetProviderCatalogue.merged(WidgetActivityPublisher.catalogueEntities(from: self.providers, now: self.now))
    }

    /// Every `<providerID>|<key>` the catalogue offers.
    private var emittedKeys: [String] {
        self.catalogue.flatMap { record in (record.accounts ?? []).map { "\(record.id)|\($0.key)" } }
    }

    @Test func `Fixture covers several accounts and the no-email key`() {
        #expect(Set(self.emittedKeys) == [
            "claude|work@example.com", "claude|home@example.com", "claude|_", "codex|solo@example.com",
        ])
    }

    @Test func `Every catalogue key resolves to the same summary the widget renders`() {
        let rendered = self.snapshot
        #expect(Set(self.emittedKeys) == Set(rendered.topProviders.map(\.id)))
        for key in self.emittedKeys {
            let entry = CodexBarWidgetEntry(
                date: self.now,
                configuration: .init(mode: .overview),
                snapshot: rendered,
                accountChoice: key)
            #expect(WidgetProviderSelection.quotaAccount(for: entry)?.id == key)
        }
    }

    @available(iOS 27.0, *)
    @Test func `Keys survive the account entity and the configuration adapter unchanged`() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("account-round-trip-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try WidgetProviderCatalogue.write(
            WidgetActivityPublisher.catalogueEntities(from: self.providers, now: self.now),
            to: url)

        for record in self.catalogue {
            let query = ProviderQuotaAccountAppEntityQuery(providerID: record.id, catalogueURL: url)
            let suggested = try await query.suggestedEntities().dropFirst()
            let expected = (record.accounts ?? []).map { "\(record.id)|\($0.key)" }
            #expect(Set(suggested.map(\.id)) == Set(expected))

            let provider = StatusWidgetProviderAppEntity(id: record.id, displayString: record.name)
            for entity in suggested {
                // The id the picker stores comes back from the lookup with its label ...
                let resolved = try #require(try await query.entities(for: [entity.id]).first)
                #expect(resolved == entity)
                // ... and the adapter hands it to the timeline unchanged.
                #expect(StatusWidgetConfigurationAdapter.accountChoice(
                    from: .init(provider: provider, account: resolved)) == entity.id)
            }
        }
    }

    @available(iOS 27.0, *)
    @Test func `An unknown account id shows as unavailable and keeps its id in the picker`() async throws {
        let rendered = self.snapshot
        func entry(_ choice: String?) -> CodexBarWidgetEntry {
            CodexBarWidgetEntry(
                date: self.now,
                configuration: .init(mode: .overview),
                snapshot: rendered,
                accountChoice: choice)
        }
        let missing = try #require(WidgetProviderSelection.quotaAccount(for: entry("claude|gone@example.com")))
        #expect(missing.id == "claude|gone@example.com" && missing.isError)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("account-round-trip-unknown-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try WidgetProviderCatalogue.write(
            WidgetActivityPublisher.catalogueEntities(from: self.providers, now: self.now),
            to: url)
        let query = ProviderQuotaAccountAppEntityQuery(providerID: "claude", catalogueURL: url)
        let unknown = try #require(try await query.entities(for: ["claude|gone@example.com"]).first)
        #expect(unknown.id == "claude|gone@example.com")
        #expect(unknown.displayString == "gone@example.com")

        // A choice made for another provider never reaches the timeline.
        let codex = StatusWidgetProviderAppEntity(id: "codex", displayString: "Codex")
        #expect(StatusWidgetConfigurationAdapter.accountChoice(
            from: .init(provider: codex, account: unknown)) == nil)
    }

    @Test func `Merging accounts of one provider keeps the first default window and unions accounts`() {
        // d445fce34: the default window comes from the first account that has
        // one; later accounts only add windows and accounts.
        let window = { (id: String) in WidgetProviderWindowRecord(id: id, label: id, windowMinutes: 10080) }
        let merged = WidgetProviderCatalogue.merged([
            WidgetProviderRecord(
                id: "claude",
                name: "Claude",
                windows: [window("primary")],
                defaultWindowID: nil,
                accounts: [.init(key: "a", label: "a")]),
            WidgetProviderRecord(
                id: "claude",
                name: "Claude",
                windows: [window("primary"), window("secondary")],
                defaultWindowID: "secondary",
                accounts: [.init(key: "b", label: "b")]),
            WidgetProviderRecord(
                id: "claude",
                name: "Claude",
                windows: [window("tertiary")],
                defaultWindowID: "tertiary",
                accounts: [.init(key: "a", label: "a")]),
        ])
        #expect(merged.count == 1)
        #expect(merged[0].defaultWindowID == "secondary")
        #expect(merged[0].windows?.map(\.id) == ["primary", "secondary", "tertiary"])
        #expect(merged[0].accounts?.map(\.key) == ["a", "b"])
    }

    // MARK: Degraded reads: an iPad that was offline for two days

    /// The user's four widgets: three Claude accounts chosen by key and a Codex widget left on automatic.
    private static let choices = ["claude|la@example.com", "claude|ethan@example.com", "claude|audi@example.com"]

    private func degradedFleet(_ accounts: [(email: String, label: String, weekly: Double)], codex: Bool, at time: Date)
        -> SyncedUsageSnapshot
    {
        func windows(_ weekly: Double) -> [SyncRateWindow] {
            [
                SyncRateWindow(
                    id: "weekly",
                    label: "Weekly",
                    usedPercent: weekly,
                    windowMinutes: 10080,
                    resetsAt: time.addingTimeInterval(5 * 86400),
                    resetDescription: nil),
                SyncRateWindow(
                    id: "session",
                    label: "Session",
                    usedPercent: 40,
                    windowMinutes: 300,
                    resetsAt: time.addingTimeInterval(3600),
                    resetDescription: nil),
            ]
        }
        var providers = accounts.map { account in
            ProviderUsageSnapshot(
                providerID: "claude",
                providerName: "Claude",
                primary: windows(account.weekly)[1],
                secondary: windows(account.weekly)[0],
                accountEmail: account.email,
                loginMethod: nil,
                statusMessage: nil,
                isError: false,
                lastUpdated: time,
                rateWindows: windows(account.weekly),
                accountLabel: account.label)
        }
        if codex {
            providers.append(ProviderUsageSnapshot(
                providerID: "codex",
                providerName: "Codex",
                primary: windows(75)[0],
                secondary: nil,
                accountEmail: "solo@example.com",
                loginMethod: nil,
                statusMessage: nil,
                isError: false,
                lastUpdated: time,
                rateWindows: [windows(75)[0]]))
        }
        return SyncedUsageSnapshot(providers: providers, syncTimestamp: time, deviceName: "Mac", deviceID: "mac")
    }

    private var fullFleet: [(email: String, label: String, weekly: Double)] {
        [("la@example.com", "la", 66), ("ethan@example.com", "ethan", 26), ("audi@example.com", "Audi", 82)]
    }

    /// What each of the four widgets shows: "<label> <weekly%>", or "<label> unavailable".
    private func fourWidgets(_ snapshot: CodexBarWidgetSnapshot, at now: Date) -> [String] {
        let claude = Self.choices.map { choice -> String in
            let entry = CodexBarWidgetEntry(
                date: now, configuration: .init(mode: .overview), snapshot: snapshot, accountChoice: choice)
            return self.describe(WidgetProviderSelection.quotaAccount(for: entry), now: now)
        }
        let codexConfiguration = CodexBarWidgetConfigurationIntent(
            mode: .overview, colorStyle: .colorful, providers: [WidgetProviderEntity(id: "codex", name: "Codex")])
        let codex = WidgetProviderSelection.quotaAccount(
            for: CodexBarWidgetEntry(date: now, configuration: codexConfiguration, snapshot: snapshot))
        return claude + [self.describe(codex, now: now)]
    }

    private func describe(_ summary: CodexBarWidgetProviderSummary?, now: Date) -> String {
        guard let summary else { return "none" }
        let name = summary.accountLabel ?? summary.providerName
        if summary.isError { return "\(name) unavailable" }
        let weekly = WidgetProviderSelection.overviewFigures(for: summary, selection: .manual, now: now).usagePercent
        return "\(name) \(weekly.map { String(Int($0)) } ?? "-")"
    }

    /// Runs the widget read the way the timeline does, with the memory a full read left behind.
    private func widgetsAfterTwoDays(
        result: MultiDeviceSyncResult,
        kvs: SyncedUsageSnapshot?) -> (before: [String], after: [String], stale: Bool)
    {
        let last = self.now
        let full = CodexBarWidgetSnapshotBuilder.makeSnapshot(
            from: .success([self.degradedFleet(self.fullFleet, codex: true, at: last)]), now: last)
        let memory = WidgetLastKnownAccounts.reconciled(full, accountChoice: nil, remembered: [], now: last).remembered
        let later = last.addingTimeInterval(2 * 86400)
        let raw = CodexBarWidgetSnapshotBuilder.makeSnapshot(from: result, fallbackKVSSnapshot: kvs, now: later)
        let before = self.fourWidgets(raw, at: later)
        // Each widget reconciles with its own choice; the Codex widget has none.
        let after = (Self.choices + [nil]).enumerated().map { index, choice in
            let snapshot = WidgetLastKnownAccounts.reconciled(
                raw, accountChoice: choice, remembered: memory, now: later).snapshot
            return self.fourWidgets(snapshot, at: later)[index]
        }
        let stale = WidgetLastKnownAccounts.reconciled(raw, accountChoice: nil, remembered: memory, now: later)
            .snapshot.isStale
        return (before, after, stale)
    }

    @Test func `Offline with the other Mac's KVS keeps all four widgets on their own accounts`() {
        // KVS holds only the last-writing Mac's snapshot: here a Mac that knows only Audi.
        let otherMac = self.degradedFleet(
            [("audi@example.com", "Audi", 90)], codex: false, at: self.now.addingTimeInterval(86400))
        let run = self.widgetsAfterTwoDays(result: .error(.networkUnavailable), kvs: otherMac)
        #expect(run.before == ["la unavailable", "ethan unavailable", "Audi 90", "Codex unavailable"])
        #expect(run.after == ["la 66", "ethan 26", "Audi 90", "solo 75"])
        #expect(run.stale)
    }

    @Test func `Offline without KVS shows the remembered accounts instead of no data`() {
        let run = self.widgetsAfterTwoDays(result: .error(.networkUnavailable), kvs: nil)
        #expect(run.before == ["la unavailable", "ethan unavailable", "audi unavailable", "Codex unavailable"])
        #expect(run.after == ["la 66", "ethan 26", "Audi 82", "solo 75"])
        #expect(run.stale)
    }

    @Test func `A read missing one account lends only that widget its remembered copy`() {
        let partial = self.degradedFleet(
            [("la@example.com", "la", 70), ("audi@example.com", "Audi", 85)],
            codex: true,
            at: self.now.addingTimeInterval(2 * 86400))
        let run = self.widgetsAfterTwoDays(result: .success([partial]), kvs: nil)
        #expect(run.before == ["la 70", "ethan unavailable", "Audi 85", "solo 75"])
        #expect(run.after == ["la 70", "ethan 26", "Audi 85", "solo 75"])

        // Widgets without that choice (the overview) do not revive it.
        let later = self.now.addingTimeInterval(2 * 86400)
        let full = CodexBarWidgetSnapshotBuilder.makeSnapshot(
            from: .success([self.degradedFleet(self.fullFleet, codex: true, at: self.now)]), now: self.now)
        let memory = WidgetLastKnownAccounts.reconciled(full, accountChoice: nil, remembered: [], now: self.now)
            .remembered
        let overview = WidgetLastKnownAccounts.reconciled(
            CodexBarWidgetSnapshotBuilder.makeSnapshot(from: .success([partial]), now: later),
            accountChoice: nil,
            remembered: memory,
            now: later)
        #expect(!overview.snapshot.topProviders.contains { $0.id == "claude|ethan@example.com" })
        #expect(overview.remembered.contains { $0.id == "claude|ethan@example.com" })
    }

    @Test func `Remembered accounts age: the session resets to zero and a week-old memory is dropped`() {
        let full = CodexBarWidgetSnapshotBuilder.makeSnapshot(
            from: .success([self.degradedFleet(self.fullFleet, codex: true, at: self.now)]), now: self.now)
        let memory = WidgetLastKnownAccounts.reconciled(full, accountChoice: nil, remembered: [], now: self.now)
            .remembered
        let later = self.now.addingTimeInterval(2 * 86400)
        let lent = WidgetLastKnownAccounts.reconciled(
            .error("offline", now: later), accountChoice: nil, remembered: memory, now: later).snapshot
        let la = lent.topProviders.first { $0.id == Self.choices[0] }
        #expect(la?.sessionUsedPercent == 0 && la?.sessionResetsAt == nil)

        let weekLater = self.now.addingTimeInterval(8 * 86400)
        let gone = WidgetLastKnownAccounts.reconciled(
            .error("offline", now: weekLater), accountChoice: nil, remembered: memory, now: weekLater)
        #expect(gone.remembered.isEmpty && gone.snapshot.state == .error)
    }
}
