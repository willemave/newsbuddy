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

struct EditorialColumnLabel: View {
    let text: String
    @ScaledMetric(relativeTo: .caption) private var scaledWidth = LayoutMetrics.timeColumnWidth
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Text(text)
            .font(.editorialTimeColumn)
            .monospacedDigit()
            .foregroundStyle(Color.onSurfaceTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.68)
            .frame(width: typeSize.isAccessibilitySize ? scaledWidth : LayoutMetrics.timeColumnWidth, alignment: .leading)
    }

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

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LayoutMetrics.timeColumnGap) {
            EditorialColumnLabel(text: String(number))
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
