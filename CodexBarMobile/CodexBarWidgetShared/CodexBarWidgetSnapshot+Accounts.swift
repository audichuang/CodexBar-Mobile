import CodexBarSync
import Foundation

// Fork: per-account widget summaries (account label, session window) and the
// accounts widget's sample data. The stored fields live on
// `CodexBarWidgetProviderSummary` in CodexBarWidgetSnapshot.swift.

extension CodexBarWidgetSnapshot {
    #if targetEnvironment(simulator)
    static func withSampleClaudeAccounts(
        _ providers: [CodexBarWidgetProviderSummary],
        now: Date) -> [CodexBarWidgetProviderSummary]
    {
        let accounts = Self.sampleClaudeAccounts(now: now)
        return providers.flatMap { $0.id == "claude|sample" ? [accounts[0]] : [$0] } + accounts.dropFirst()
    }
    #endif

    /// The weekly reset `CodexBarWidgetPaceSummary.sample` uses for its lane.
    private static func sampleAccountWeeklyReset(now: Date, days: Double) -> Date {
        now.addingTimeInterval(-120).addingTimeInterval(days * 86400)
    }

    /// Three Claude accounts for the accounts widget's gallery preview.
    static func sampleClaudeAccounts(now: Date) -> [CodexBarWidgetProviderSummary] {
        let samples: [(label: String, session: Double?, sessionHours: Double, weekly: Double, days: Double)] = [
            ("Work", 12, 2.6, 8, 6.0),
            ("Personal", 92, 1.5, 64, 2.4),
            ("Side", nil, 0, 5, 5.6),
        ]
        return samples.map { sample in
            CodexBarWidgetProviderSummary(
                id: "claude|\(sample.label)",
                providerName: "Claude",
                providerID: "claude",
                loginMethod: "Max",
                usagePercent: max(sample.session ?? 0, sample.weekly),
                todayCostUSD: nil,
                thirtyDayCostUSD: nil,
                tokensToday: nil,
                isError: false,
                statusMessage: nil,
                lastUpdated: now.addingTimeInterval(-240),
                weeklyResetsAt: self.sampleAccountWeeklyReset(now: now, days: sample.days),
                weeklyUsedPercent: sample.weekly,
                accountLabel: sample.label,
                sessionUsedPercent: sample.session,
                sessionResetsAt: sample.session.map { _ in now.addingTimeInterval(sample.sessionHours * 3600) },
                sessionWindowMinutes: 300)
        }
    }

    static func accountsPreview(now: Date = .now) -> CodexBarWidgetSnapshot {
        let accounts = Self.sampleClaudeAccounts(now: now)
        return CodexBarWidgetSnapshot(
            state: .placeholder,
            generatedAt: now,
            latestSyncAt: now.addingTimeInterval(-240),
            deviceCount: 1,
            providerCount: accounts.count,
            errorCount: 0,
            todayCostUSD: nil,
            thirtyDayCostUSD: nil,
            todayTokens: nil,
            maxUsagePercent: accounts.compactMap(\.usagePercent).max(),
            topProviders: accounts,
            message: nil,
            isStale: false)
    }
}

extension CodexBarWidgetSnapshotBuilder {
    /// The shortest window under a day, e.g. Claude's 5-hour session.
    static func sessionWindow(for provider: ProviderUsageSnapshot) -> SyncRateWindow? {
        provider.allRateWindows
            .filter { window in
                guard window.usageKnown, !window.isSyntheticPlaceholder, window.usedPercent.isFinite,
                      let minutes = window.windowMinutes
                else { return false }
                return minutes > 0 && minutes < 24 * 60
            }
            .min { ($0.windowMinutes ?? 0) < ($1.windowMinutes ?? 0) }
    }

    /// The account part of a summary id; also keys the widget account choice.
    static func accountKey(for provider: ProviderUsageSnapshot) -> String {
        provider.accountEmail ?? "_"
    }

    static func accountLabel(label: String?, email: String?, organization: String?) -> String? {
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            // Labels that are emails (Antigravity names accounts by address) keep the local part.
            return label.contains("@") ? self.accountLabel(label: nil, email: label, organization: nil) : label
        }
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            let local = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
            return local.isEmpty ? email : local
        }
        guard let organization = organization?.trimmingCharacters(in: .whitespacesAndNewlines),
              !organization.isEmpty
        else { return nil }
        return organization
    }
}

extension WidgetProviderSelection {
    /// A chosen provider quota account this read did not return, keyed like
    /// `CodexBarWidgetSnapshotBuilder.accountKey` ("provider|email").
    static func unavailableAccount(_ choice: String, in entry: CodexBarWidgetEntry) -> CodexBarWidgetProviderSummary {
        let parts = choice.split(separator: "|", maxSplits: 1).map(String.init)
        let providerID = parts.first ?? choice
        let email = parts.count > 1 && parts[1] != "_" ? parts[1] : nil
        let name = entry.snapshot.topProviders.first { $0.providerID == providerID }?.providerName
            ?? entry.configuration.providers?.first { $0.id == providerID }?.name
            ?? providerID
        return CodexBarWidgetProviderSummary(
            id: choice,
            providerName: name,
            providerID: providerID,
            loginMethod: nil,
            usagePercent: nil,
            todayCostUSD: nil,
            thirtyDayCostUSD: nil,
            tokensToday: nil,
            isError: true,
            statusMessage: String(localized: "Unavailable"),
            lastUpdated: entry.date,
            accountLabel: CodexBarWidgetSnapshotBuilder.accountLabel(label: nil, email: email, organization: nil))
    }
}

/// Fork: the accounts the widget last saw on a full CloudKit read. A degraded read (an offline
/// iPad falls back to KVS, which holds only the last-writing Mac's snapshot, or to nothing; or a
/// CloudKit read that misses an account) would otherwise drop or swap a chosen account. The
/// remembered copy keeps its last numbers; its old `lastUpdated` and `isStale` show the stale mark.
enum WidgetLastKnownAccounts {
    /// Older memories are dropped so a removed account does not linger.
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ForkIdentity.appGroup)?
            .appendingPathComponent("widget-last-known-accounts.json")
    }

    /// The timeline hook: reads the memory, reconciles, and saves the memory when it changed.
    static func reconcile(
        _ snapshot: CodexBarWidgetSnapshot,
        accountChoice: String?,
        now: Date) -> CodexBarWidgetSnapshot
    {
        guard let url = self.url else { return snapshot }
        let remembered = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([CodexBarWidgetProviderSummary].self, from: $0) } ?? []
        let result = self.reconciled(snapshot, accountChoice: accountChoice, remembered: remembered, now: now)
        if result.remembered != remembered, let data = try? JSONEncoder().encode(result.remembered) {
            try? data.write(to: url, options: .atomic)
        }
        return result.snapshot
    }

    static func reconciled(
        _ snapshot: CodexBarWidgetSnapshot,
        accountChoice: String?,
        remembered: [CodexBarWidgetProviderSummary],
        now: Date) -> (snapshot: CodexBarWidgetSnapshot, remembered: [CodexBarWidgetProviderSummary])
    {
        // The KVS fallback after a CloudKit error carries the error as its message.
        let fullRead = snapshot.state == .loaded && snapshot.message == nil
        var memory = remembered.filter { now.timeIntervalSince($0.lastUpdated) < self.maxAge }
        if fullRead {
            // An account that errors this time keeps its last good numbers in memory.
            let good = snapshot.topProviders.filter { !$0.isError }
            let goodIDs = Set(good.map(\.id))
            memory = good + memory.filter { !goodIDs.contains($0.id) }
        }
        let shown = Set(snapshot.topProviders.map(\.id))
        let missing = memory.filter { !shown.contains($0.id) }
        // A full read lends only this widget's chosen account, so no widget revives a removed one.
        let lent = fullRead ? missing.filter { $0.id == accountChoice } : missing
        guard !lent.isEmpty else { return (snapshot, memory) }
        let providers = snapshot.topProviders + lent.map { $0.aged(now: now) }
        return (CodexBarWidgetSnapshot(
            state: .loaded,
            generatedAt: snapshot.generatedAt,
            latestSyncAt: snapshot.latestSyncAt ?? lent.map(\.lastUpdated).max(),
            deviceCount: snapshot.deviceCount,
            providerCount: providers.count,
            errorCount: providers.count(where: \.isError),
            todayCostUSD: snapshot.todayCostUSD,
            todayCostIsLowerBound: snapshot.todayCostIsLowerBound,
            thirtyDayCostUSD: snapshot.thirtyDayCostUSD,
            todayTokens: snapshot.todayTokens,
            maxUsagePercent: providers.compactMap(\.usagePercent).max(),
            topProviders: providers,
            message: snapshot.message,
            isStale: snapshot.isStale || !fullRead), memory)
    }
}

extension CodexBarWidgetProviderSummary {
    /// A remembered summary as of `now`: a session whose reset has passed has started over at
    /// zero, as `CodexBarWidgetSnapshotBuilder.summary` does. Weekly figures already age in
    /// `WidgetProviderSelection.overviewFigures`.
    fileprivate func aged(now: Date) -> CodexBarWidgetProviderSummary {
        guard let reset = self.sessionResetsAt, reset <= now else { return self }
        return CodexBarWidgetProviderSummary(
            id: self.id,
            providerName: self.providerName,
            providerID: self.providerID,
            loginMethod: self.loginMethod,
            usagePercent: self.usagePercent,
            resetsAt: self.resetsAt,
            todayCostUSD: self.todayCostUSD,
            todayCostIsLowerBound: self.todayCostIsLowerBound,
            thirtyDayCostUSD: self.thirtyDayCostUSD,
            tokensToday: self.tokensToday,
            isError: self.isError,
            statusMessage: self.statusMessage,
            lastUpdated: self.lastUpdated,
            quotaPace: self.quotaPace,
            weeklyResetsAt: self.weeklyResetsAt,
            weeklyUsedPercent: self.weeklyUsedPercent,
            accountLabel: self.accountLabel,
            sessionUsedPercent: self.sessionUsedPercent.map { _ in 0 },
            sessionResetsAt: nil,
            sessionWindowMinutes: self.sessionWindowMinutes)
    }
}
