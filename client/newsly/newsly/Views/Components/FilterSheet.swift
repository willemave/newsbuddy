//
//  FilterSheet.swift
//  newsly
//
//  Created by Assistant on 7/9/25.
//

import SwiftUI

struct FilterSheet: View {
    @Binding var selectedContentType: String
    @Binding var selectedDate: String

    let contentTypes: [String]
    let availableDates: [String]

    var body: some View {
        EditorialSheetContainer(fallbackHeight: 340) {
            VStack(alignment: .leading, spacing: 0) {
                MiniSheetHeader(
                    title: "Filters",
                    titleAccessibilityIdentifier: "filters.sheet"
                )

                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Content type")
                            .font(.appFootnote)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .padding(.bottom, 6)

                        MiniSheetOptionRow(
                            title: "All types",
                            isSelected: selectedContentType == "all",
                            action: { selectedContentType = "all" }
                        )

                        ForEach(contentTypes, id: \.self) { type in
                            HairlineRule()
                            MiniSheetOptionRow(
                                title: displayLabel(for: type),
                                isSelected: selectedContentType == type,
                                action: { selectedContentType = type }
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 0) {
                        Text("Date")
                            .font(.appFootnote)
                            .foregroundStyle(Color.onSurfaceSecondary)
                            .padding(.bottom, 6)

                        Menu {
                            Button("All dates") {
                                selectedDate = ""
                            }
                            ForEach(availableDates, id: \.self) { date in
                                Button(formatDate(date)) {
                                    selectedDate = date
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Text(selectedDateTitle)
                                    .font(.sheetRowTitle)
                                    .foregroundStyle(Color.onSurface)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.appSymbol(size: 13, weight: .semibold))
                                    .foregroundStyle(Color.onSurfaceSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Date")
                        .accessibilityValue(selectedDateTitle)
                    }
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.bottom, 20)
            }
        }
    }

    private static let inputDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private func displayLabel(for type: String) -> String {
        let normalized = type.replacingOccurrences(of: "_", with: " ")
        guard let first = normalized.first else { return normalized }
        return first.uppercased() + normalized.dropFirst()
    }

    private func formatDate(_ dateString: String) -> String {
        guard let date = Self.inputDateFormatter.date(from: dateString) else {
            return dateString
        }
        return Self.displayDateFormatter.string(from: date)
    }

    private var selectedDateTitle: String {
        selectedDate.isEmpty ? "All dates" : formatDate(selectedDate)
    }
}
