import SwiftUI

enum EditorialSectionMetrics {
    static let ruleThickness: CGFloat = 1
    static let ruleTopSpacing: CGFloat = 28
    static let ruleBottomSpacing: CGFloat = 20
    static let headingBottomSpacing: CGFloat = 8
    static let titledListHeadingBottomSpacing: CGFloat = 14
    static let itemHeadingBottomSpacing: CGFloat = 10
    static let itemDividerVerticalPadding: CGFloat = 14
}

struct EditorialDetailRule: View {
    var body: some View {
        Rectangle()
            .fill(Color.outlineVariant)
            .frame(height: EditorialSectionMetrics.ruleThickness)
            .accessibilityHidden(true)
    }
}

struct EditorialItemDivider: View {
    var body: some View {
        EditorialDetailRule()
            .padding(.vertical, EditorialSectionMetrics.itemDividerVerticalPadding)
    }
}

struct ReaderSectionHeader<Accessory: View>: View {
    private let title: String
    private let showsTopRule: Bool
    @ViewBuilder private let accessory: () -> Accessory

    init(
        _ title: String,
        showsTopRule: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self.showsTopRule = showsTopRule
        self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsTopRule {
                EditorialDetailRule()
                    .padding(.top, EditorialSectionMetrics.ruleTopSpacing)
                    .padding(.bottom, EditorialSectionMetrics.ruleBottomSpacing)
            }

            HStack(spacing: 12) {
                Text(title)
                    .font(.editorialDetailSectionHeading)
                    .tracking(-0.2)
                    .foregroundStyle(Color.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                accessory()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension ReaderSectionHeader where Accessory == EmptyView {
    init(_ title: String, showsTopRule: Bool = false) {
        self.init(title, showsTopRule: showsTopRule) { EmptyView() }
    }
}

enum EditorialAgeFormatter {
    static func age(_ date: Date?, now: Date = AppClock.now) -> String {
        guard let date, date != .distantPast else { return "" }
        let days = Int(now.timeIntervalSince(date) / 86_400)
        if days >= 365 { return "\(days / 365)y" }
        if days >= 7 { return "\(days / 7)w" }
        let value = ContentTimestampFormatter.compactRelativeText(from: date, now: now)
        return value.hasSuffix(" ago") ? String(value.dropLast(4)) : value
    }
}

struct EditorialKeyPointRow: View {
    let number: Int
    let text: String
    @ScaledMetric(relativeTo: .footnote) private var numberWidth = LayoutMetrics.keyPointNumberWidth

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LayoutMetrics.keyPointNumberGap) {
            Text(String(number))
                .font(.appFootnote.weight(.medium))
                .foregroundStyle(Color.onSurfaceTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: numberWidth, alignment: .leading)
            Text(text)
                .font(.editorialReadingBody)
                .lineSpacing(6)
                .foregroundStyle(Color.readerBodyText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 24) {
        ReaderSectionHeader("Key points")

        ReaderSectionHeader("Comments") {
            Spacer(minLength: 10)
            Image(systemName: "bubble.left.and.bubble.right")
                .foregroundColor(Color.onSurfaceSecondary)
            Image(systemName: "arrow.up.right.square")
                .foregroundColor(Color.onSurfaceSecondary)
        }

        ReaderSectionHeader("Takeaway")
    }
    .padding()
    .background(Color.surfacePrimary)
}
