import SwiftUI

struct ReaderSectionHeader<Accessory: View>: View {
    private let title: String
    @ViewBuilder private let accessory: () -> Accessory

    init(_ title: String, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.appBodyCompact.weight(.semibold))
                .foregroundStyle(Color.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            accessory()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ReaderSectionHeader where Accessory == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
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
