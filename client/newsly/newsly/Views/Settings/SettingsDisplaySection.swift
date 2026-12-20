//
//  SettingsDisplaySection.swift
//  newsly
//

import SwiftUI

struct SettingsDisplaySection: View {
    let settings: AppSettings
    var readingExperience: ReadingExperience? = nil
    var isUpdatingReadingExperience = false
    var onSelectReadingExperience: ((ReadingExperience) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Display", font: .appSubheadline.weight(.semibold))

            VStack(spacing: 0) {
                if let readingExperience, let onSelectReadingExperience {
                    newsLayoutRow(
                        selection: readingExperience,
                        onSelect: onSelectReadingExperience
                    )
                    RowDivider(leadingInset: Spacing.rowHorizontal)
                }
                textSizeRow
            }
            .settingsCard()
        }
    }

    private func newsLayoutRow(
        selection: ReadingExperience,
        onSelect: @escaping (ReadingExperience) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "newspaper")

                Text("News Layout")
                    .font(.appControl)
                    .foregroundStyle(Color.onSurface)

                Spacer(minLength: 8)

                if isUpdatingReadingExperience {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Picker(
                "News Layout",
                selection: Binding(
                    get: { selection },
                    set: { newValue in
                        guard newValue != selection else { return }
                        onSelect(newValue)
                    }
                )
            ) {
                Text("Stories").tag(ReadingExperience.stories)
                Text("Briefing").tag(ReadingExperience.briefing)
            }
            .pickerStyle(.segmented)
            .disabled(isUpdatingReadingExperience)
            .accessibilityIdentifier("settings.display.news_layout")
        }
        .padding(.horizontal, Spacing.rowHorizontal)
        .padding(.vertical, Spacing.rowVertical)
    }

    private var textSizeRow: some View {
        VStack(spacing: 0) {
            textSizeSlider(
                icon: "textformat.size",
                title: "App Text Size",
                valueLabel: AppTextSize(index: settings.appTextSizeIndex).label,
                value: Binding(
                    get: { Double(settings.appTextSizeIndex) },
                    set: { settings.setAppTextSize(Int($0.rounded())) }
                ),
                range: 0...3
            )

            RowDivider(leadingInset: Spacing.rowHorizontal)

            textSizeSlider(
                icon: "book",
                title: "Content Text Size",
                valueLabel: ContentTextSize(index: settings.contentTextSizeIndex).label,
                value: Binding(
                    get: { Double(settings.contentTextSizeIndex) },
                    set: { settings.setContentTextSize(Int($0.rounded())) }
                ),
                range: 0...4
            )
        }
    }

    /// The slider spans the full row width rather than starting at the text inset:
    /// a control that reads as "drag me end to end" should not be visually clipped
    /// by an icon gutter it has no relationship to.
    private func textSizeSlider(
        icon: String,
        title: String,
        valueLabel: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: icon)

                Text(title)
                    .font(.appControl)
                    .foregroundStyle(Color.onSurface)

                Spacer(minLength: 8)

                Text(valueLabel)
                    .font(.appSubheadline)
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .accessibilityHidden(true)
            }

            HStack(spacing: 10) {
                Text("A")
                    .font(.appSymbol(size: 13, weight: .medium))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .accessibilityHidden(true)

                Slider(value: value, in: range, step: 1)
                    .tint(Color.onSurface)
                    .accessibilityLabel(title)
                    .accessibilityValue(textSizeAccessibilityValue(value.wrappedValue, range: range))

                Text("A")
                    .font(.appSymbol(size: 20, weight: .medium))
                    .foregroundStyle(Color.onSurfaceSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .sensoryFeedback(.selection, trigger: Int(value.wrappedValue.rounded()))
        }
        .padding(.horizontal, Spacing.rowHorizontal)
        .padding(.vertical, Spacing.rowVertical)
    }

    private func textSizeAccessibilityValue(_ value: Double, range: ClosedRange<Double>) -> String {
        let stepCount = Int(range.upperBound - range.lowerBound) + 1
        let clampedValue = min(max(value, range.lowerBound), range.upperBound)
        let currentStep = Int(clampedValue - range.lowerBound) + 1
        return "\(currentStep) of \(stepCount)"
    }
}
