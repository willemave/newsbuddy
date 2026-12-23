import SwiftUI

struct SettingsLegalSection: View {
    private let links: [(title: String, icon: String, url: URL)] = [
        ("Privacy policy", "hand.raised", URL(string: "https://news.willemsavenue.com/privacy")!),
        ("Support", "questionmark.circle", URL(string: "https://news.willemsavenue.com/support")!),
        ("Terms of use", "doc.text", URL(string: "https://news.willemsavenue.com/terms")!),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Legal & support", font: .appSubheadline.weight(.semibold))
            VStack(spacing: 0) {
                ForEach(Array(links.enumerated()), id: \.element.title) { index, link in
                    if index > 0 { RowDivider(leadingInset: Spacing.appHorizontalMargin) }
                    Link(destination: link.url) {
                        SettingsRow(icon: link.icon, title: link.title) { NavigationChevron() }
                    }
                    .buttonStyle(.plain)
                }
            }
            .settingsCard()

            Text("Newsbuddy uses external AI services to process content and instructions you submit.")
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurfaceTertiary)
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 10)
        }
    }
}
