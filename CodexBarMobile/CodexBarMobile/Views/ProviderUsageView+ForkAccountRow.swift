import SwiftUI

struct ForkProviderAccountRow: View {
    let line: String?
    let providerID: String
    let loginMethod: String?
    let hidePersonalInfo: Bool
    let locale: Locale

    var displayPlan: String? {
        self.loginMethod.map {
            let localized = ProviderDetailLocalization.localizedValue(
                $0, providerID: self.providerID, locale: self.locale)
            return MobilePersonalInfoRedactor.redactEmails(
                in: localized, isEnabled: self.hidePersonalInfo) ?? localized
        }
    }

    /// Email + plan badge. The email stays on one line (middle truncation);
    /// when it cannot fit beside the badge (large Dynamic Type, long email) the
    /// badge drops below it instead of squeezing the email into a char-wrapped column.
    var body: some View {
        let plan = self.displayPlan
        if self.line != nil || plan != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    self.accountEmailLabel(self.line)
                    self.planBadge(plan)
                }
                VStack(alignment: .leading, spacing: 4) {
                    self.accountEmailLabel(self.line)
                    self.planBadge(plan)
                }
            }
        }
    }

    @ViewBuilder
    private func accountEmailLabel(_ line: String?) -> some View {
        if let line {
            HStack(spacing: 4) {
                Image(systemName: "person.circle.fill")
                    .font(.caption)
                Text(line)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("provider-card-subtitle-\(self.providerID)")
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func planBadge(_ plan: String?) -> some View {
        if let plan {
            Text(plan)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }
    }
}
