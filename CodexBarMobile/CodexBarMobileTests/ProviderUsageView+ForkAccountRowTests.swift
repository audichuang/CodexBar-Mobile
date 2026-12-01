import Foundation
import Testing
@testable import CodexBarMobile

@MainActor
struct ProviderUsageViewForkAccountRowTests {
    @Test
    func `the wrapped account row uses the reader locale for synced plan labels`() {
        let row = ForkProviderAccountRow(
            line: "account",
            providerID: "helmcode",
            loginMethod: "Dashboard session",
            hidePersonalInfo: false,
            locale: Locale(identifier: "zh-Hant"))
        #expect(row.displayPlan == "控制台工作階段")
    }

    @Test
    func `the wrapped account row respects personal info privacy`() {
        let row = ForkProviderAccountRow(
            line: nil,
            providerID: "claude",
            loginMethod: "OAuth (example@example.com)",
            hidePersonalInfo: true,
            locale: Locale(identifier: "en"))
        #expect(row.displayPlan?.contains("example@example.com") == false)
        #expect(row.displayPlan?.hasPrefix("OAuth (") == true)
    }

    @Test
    func `a missing plan remains absent`() {
        let row = ForkProviderAccountRow(
            line: "account",
            providerID: "claude",
            loginMethod: nil,
            hidePersonalInfo: false,
            locale: Locale(identifier: "en"))
        #expect(row.displayPlan == nil)
    }
}
