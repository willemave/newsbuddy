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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Info card
                    infoCard

                    if let stats = config.stats, stats.hasVisibleStats {
                        if let issue = stats.issueSummary {
                            sourceIssueBanner(issue)
                        }
                        statsCard(stats)
                    }

                    // Settings card
                    settingsCard

                    // Error message
                    if let error = viewModel.errorMessage {
                        errorBanner(error)
                    }

                    // Delete button
                    deleteButton

                    Spacer(minLength: 40)
                }
                .padding()
            }
            .background(Color.surfacePrimary)
            .navigationTitle("Source Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    saveButton
                }
            }
            .alert("Delete Source", isPresented: $showingDeleteAlert) {
                Button("Cancel", role: .cancel) { }
                Button("Delete", role: .destructive) {
                    Task {
                        await viewModel.deleteConfig(config)
                        dismiss()
                    }
                }
            } message: {
                Text("Are you sure you want to delete this source? This action cannot be undone.")
            }
        }
    }

    // MARK: - Info Card

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("INFORMATION")
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.onSurfaceSecondary)
                .tracking(0.5)

            HStack {
                Text("Type")
                    .font(.appControl)
                    .foregroundStyle(Color.onSurface)

                Spacer()

                HStack(spacing: 6) {
                    SourceTypeIcon(type: config.scraperType)
                        .accessibilityHidden(true)
                    Text(config.scraperType.capitalized)
                        .font(.appSubheadline.monospacedDigit())
                        .foregroundStyle(Color.onSurfaceSecondary)
                }
            }
        }
        .padding()
        .background(Color.surfaceSecondary, in: RoundedRectangle(cornerRadius: CornerRadius.control))
    }

    // MARK: - Settings Card

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SETTINGS")
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.onSurfaceSecondary)
                .tracking(0.5)

            // Active toggle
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
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Active")
            .accessibilityValue(isActive ? "On" : "Off")

            Divider()

            // Display name
            VStack(alignment: .leading, spacing: 6) {
                Text("Display Name")
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)

                FormTextField(
                    placeholder: "Display Name",
                    text: $displayName,
                    backgroundColor: .surfacePrimary,
                    accessibilityLabel: "Display name"
                )
                .font(.appControl)
            }

            // Feed URL
            VStack(alignment: .leading, spacing: 6) {
                Text("Feed URL")
                    .font(.appFootnote)
                    .foregroundStyle(Color.onSurfaceSecondary)

                FormTextField(
                    placeholder: "Feed URL",
                    text: $feedURL,
                    keyboardType: .URL,
                    textInputAutocapitalization: .never,
                    autocorrectionDisabled: true,
                    backgroundColor: .surfacePrimary,
                    accessibilityLabel: "Feed URL"
                )
                .font(.appControl)
            }

            // Limit (podcasts only)
            if config.scraperType == APIScraperType.podcast_rss.rawValue {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Episode Limit (1-100)")
                        .font(.appFootnote)
                        .foregroundStyle(Color.onSurfaceSecondary)

                    FormTextField(
                        placeholder: "Optional",
                        text: $limit,
                        keyboardType: .numberPad,
                        backgroundColor: .surfacePrimary,
                        accessibilityLabel: "Episode limit"
                    )
                    .font(.appControl)
                }
            }
        }
        .padding()
        .background(Color.surfaceSecondary, in: RoundedRectangle(cornerRadius: CornerRadius.control))
    }

    private func statsCard(_ stats: ScraperConfigStats) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("STATS")
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.onSurfaceSecondary)
                .tracking(0.5)

            statLine("Items", value: "\(stats.totalCount)")
            statLine("Ready", value: "\(stats.completedCount)")
            statLine("Unread", value: "\(stats.unreadCount)")
            statLine("Processing", value: "\(stats.processingCount)")
            if stats.failedCount > 0 {
                statLine("Needs Attention", value: "\(stats.failedCount)")
            }

            if let latestProcessed = formattedTimestamp(stats.latestProcessedDate) {
                statLine("Last Processed", value: latestProcessed)
            }
            if let latestPublished = formattedTimestamp(stats.latestPublicationDate) {
                statLine("Latest Published", value: latestPublished)
            }
            if let nextExpected = formattedTimestamp(stats.nextExpectedDate) {
                statLine("Next Expected", value: nextExpected)
            }
            if let cadence = stats.cadenceSummary {
                statLine("Cadence", value: cadence)
            }
        }
        .padding()
        .background(Color.surfaceSecondary, in: RoundedRectangle(cornerRadius: CornerRadius.control))
    }

    // MARK: - Error Banner

    private func sourceIssueBanner(_ issue: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Source needs attention", systemImage: "exclamationmark.triangle.fill")
                .font(.appSubheadline.weight(.semibold))
                .foregroundStyle(Color.statusDestructive)
            Text(issue)
                .font(.appControl)
                .foregroundStyle(Color.onSurface)
            Text("Update the source URL, pause the source, or remove it if these items aren't accessible.")
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurfaceSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.statusDestructive.opacity(0.1), in: RoundedRectangle(cornerRadius: CornerRadius.control))
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.statusDestructive)
                .accessibilityHidden(true)

            Text(error)
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurface)

            Spacer()
        }
        .padding()
        .background(Color.statusDestructive.opacity(0.1), in: RoundedRectangle(cornerRadius: CornerRadius.control))
    }

    // MARK: - Delete Button

    private var deleteButton: some View {
        Button(role: .destructive) {
            showingDeleteAlert = true
        } label: {
            HStack {
                Spacer()
                Label("Delete Source", systemImage: "trash")
                    .font(.appControl.weight(.medium))
                Spacer()
            }
            .padding(.vertical, 12)
        }
        .buttonStyle(.bordered)
        .tint(Color.statusDestructive)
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
                    .fontWeight(.semibold)
            }
        }
        .disabled(isSaving || !hasChanges || feedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !limitIsValid)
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

    private func statLine(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.appControl)
                .foregroundStyle(Color.onSurface)
            Spacer()
            Text(value)
                .font(.appSubheadline.monospacedDigit())
                .foregroundStyle(Color.onSurfaceSecondary)
                .multilineTextAlignment(.trailing)
        }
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
