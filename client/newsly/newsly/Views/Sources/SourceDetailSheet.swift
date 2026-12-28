//
//  SourceDetailSheet.swift
//  newsly
//
//  Detail sheet for editing feed/podcast sources.
//

import SwiftUI

struct SourceDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: ScraperSettingsViewModel
    let config: ScraperConfig

    @State private var displayName: String
    @State private var feedURL: String
    @State private var isActive: Bool
    @State private var limit: String
    @State private var showingDeleteAlert = false
    @State private var isSaving = false

    init(viewModel: ScraperSettingsViewModel, config: ScraperConfig) {
        self.viewModel = viewModel
        self.config = config
        _displayName = State(initialValue: config.displayName ?? "")
        _feedURL = State(initialValue: config.feedURL ?? "")
        _isActive = State(initialValue: config.isActive)
        _limit = State(initialValue: config.limit.map(String.init) ?? "")
    }

    private var sheetTitle: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let name = config.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return "Source details"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    settingsGroup

                    if let stats = config.stats, stats.hasVisibleStats {
                        if let issue = stats.issueSummary {
                            sourceIssueNote(issue)
                        }
                        activityGroup(stats)
                    }

                    if let error = viewModel.errorMessage {
                        Text(error)
                            .font(.appSubheadline)
                            .foregroundStyle(Color.statusDestructive)
                    }

                    deleteRow
                }
                .padding(.horizontal, Spacing.appHorizontalMargin)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .background(Color.surfacePrimary.ignoresSafeArea())
            .appNavigationTitle(sheetTitle, accessibilityIdentifier: "source.detail.sheet")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                        .font(.appControl)
                        .foregroundStyle(Color.onSurfaceSecondary)
                        .buttonStyle(.plain)
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    saveButton
                        .fixedSize()
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .alert("Delete this source?", isPresented: $showingDeleteAlert) {
                Button("Cancel", role: .cancel) { }
                Button("Delete source", role: .destructive) {
                    Task {
                        await viewModel.deleteConfig(config)
                        dismiss()
                    }
                }
            } message: {
                Text("This can’t be undone.")
            }
        }
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(24)
    }

    // MARK: - Settings Group

    private var settingsGroup: some View {
        VStack(spacing: 0) {
            Button {
                isActive.toggle()
            } label: {
                HStack {
                    Text("Active")
                        .font(.appControl)
                        .foregroundStyle(Color.onSurface)

                    Spacer()

                    Toggle("", isOn: $isActive)
                        .labelsHidden()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Active")
            .accessibilityValue(isActive ? "On" : "Off")

            HairlineRule()

            inlineFieldRow(
                label: "Name",
                placeholder: "Optional",
                text: $displayName,
                accessibilityLabel: "Display name"
            )

            HairlineRule()

            inlineFieldRow(
                label: "Feed URL",
                placeholder: "https://…",
                text: $feedURL,
                keyboardType: .URL,
                autocapitalize: false,
                accessibilityLabel: "Feed URL"
            )

            if config.scraperType == APIScraperType.podcast_rss.rawValue {
                HairlineRule()
                inlineFieldRow(
                    label: "Episode limit",
                    placeholder: "1–100",
                    text: $limit,
                    keyboardType: .numberPad,
                    accessibilityLabel: "Episode limit"
                )
            }
        }
    }

    private func inlineFieldRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType = .default,
        autocapitalize: Bool = true,
        accessibilityLabel: String
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.appControl)
                .foregroundStyle(Color.onSurface)
                .fixedSize()

            TextField(
                accessibilityLabel,
                text: text,
                prompt: Text(placeholder).foregroundStyle(Color.onSurfaceTertiary)
            )
            .font(.appControl)
            .foregroundStyle(Color.onSurfaceSecondary)
            .multilineTextAlignment(.trailing)
            .keyboardType(keyboardType)
            .textInputAutocapitalization(autocapitalize ? .words : .never)
            .autocorrectionDisabled(!autocapitalize)
            .accessibilityLabel(accessibilityLabel)
        }
        .frame(minHeight: 48)
    }

    // MARK: - Activity Group

    private func activityGroup(_ stats: ScraperConfigStats) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Activity")
                .font(.appFootnote)
                .foregroundStyle(Color.onSurfaceSecondary)
                .padding(.bottom, 6)

            statLine("Items", value: "\(stats.totalCount)", monospacedDigits: true)
            HairlineRule()
            statLine("Unread", value: "\(stats.unreadCount)", monospacedDigits: true)

            if let latestProcessed = formattedTimestamp(stats.latestProcessedDate) {
                HairlineRule()
                statLine("Last processed", value: latestProcessed)
            }
            if let cadence = stats.cadenceSummary {
                HairlineRule()
                statLine("Cadence", value: cadence)
            }
        }
    }

    private func sourceIssueNote(_ issue: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Source needs attention")
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.statusDestructive)
            Text(issue)
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurfaceSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Delete Row

    private var deleteRow: some View {
        Button(role: .destructive) {
            showingDeleteAlert = true
        } label: {
            Text("Delete source")
                .font(.sheetRowTitle)
                .foregroundStyle(Color.statusDestructive)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("source.detail.delete")
    }

    // MARK: - Save Button

    private var saveButton: some View {
        Button {
            Task { await saveChanges() }
        } label: {
            if isSaving {
                ProgressView()
            } else {
                Text("Save")
                    .font(.appControl.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSaveDisabled ? Color.onSurfaceTertiary : Color.brandPrimary)
        .disabled(isSaveDisabled)
    }

    private var isSaveDisabled: Bool {
        isSaving || !hasChanges || feedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !limitIsValid
    }

    // MARK: - Helpers

    private var hasChanges: Bool {
        displayName != (config.displayName ?? "") ||
        feedURL != (config.feedURL ?? "") ||
        isActive != config.isActive ||
        (config.scraperType == APIScraperType.podcast_rss.rawValue && normalizedLimit != config.limit)
    }

    private var normalizedLimit: Int? {
        let trimmed = limit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Int(trimmed)
    }

    private var limitIsValid: Bool {
        guard config.scraperType == APIScraperType.podcast_rss.rawValue else { return true }
        guard let value = normalizedLimit else { return true }
        return (1...100).contains(value)
    }

    private func saveChanges() async {
        isSaving = true
        defer { isSaving = false }

        await viewModel.updateConfig(
            config,
            isActive: isActive != config.isActive ? isActive : nil,
            displayName: displayName != (config.displayName ?? "") ? displayName : nil,
            feedURL: feedURL != (config.feedURL ?? "") ? feedURL : nil,
            limit: (config.scraperType == APIScraperType.podcast_rss.rawValue && normalizedLimit != config.limit) ? normalizedLimit : nil
        )

        if viewModel.errorMessage == nil {
            dismiss()
        }
    }

    private func statLine(_ title: String, value: String, monospacedDigits: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.appControl)
                .foregroundStyle(Color.onSurface)
            Spacer()
            Text(value)
                .font(monospacedDigits ? .appSubheadline.monospacedDigit() : .appSubheadline)
                .foregroundStyle(Color.onSurfaceSecondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
    }

    private func formattedTimestamp(_ date: Date?) -> String? {
        guard let date else { return nil }
        return Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
