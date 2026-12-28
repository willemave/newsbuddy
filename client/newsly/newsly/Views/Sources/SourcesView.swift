//
//  SourcesView.swift
//  newsly
//

import SwiftUI

enum SourceListKind {
    case feed
    case podcast

    var title: String { self == .feed ? "Feed Sources" : "Podcast Sources" }
    var prefix: String { self == .feed ? "feed_sources" : "podcast_sources" }
    var icon: String { self == .feed ? "antenna.radiowaves.left.and.right" : "waveform" }
    var subtitle: String {
        self == .feed
            ? "Add RSS feeds, Substacks, or YouTube channels to start receiving content"
            : "Add podcast RSS feeds to start receiving episodes"
    }
}

private struct FeedTypeChoice: Identifiable {
    let title: String
    let value: String
    var id: String { value }
}

private enum SourcesSheetDestination: Identifiable {
    case addSource
    case sourceDetail(ScraperConfig)

    var id: String {
        switch self {
        case .addSource:
            "addSource"
        case .sourceDetail(let config):
            "sourceDetail.\(config.id)"
        }
    }
}

struct SourcesView: View {
    private let kind: SourceListKind
    @State private var newLimit = ""
    @State private var viewModel: ScraperSettingsViewModel
    @State private var activeSheet: SourcesSheetDestination?
    @State private var newFeedURL: String = ""
    @State private var newFeedName: String = ""
    @State private var newFeedType: String = APIScraperType.substack.rawValue
    @State private var addSourceError: String?
    @State private var isAddingSource = false
    private let feedTypeOptions = [
        FeedTypeChoice(title: "Substack", value: APIScraperType.substack.rawValue),
        FeedTypeChoice(title: "RSS", value: APIScraperType.atom.rawValue),
        FeedTypeChoice(title: "YouTube", value: APIScraperType.youtube.rawValue),
    ]

    init(kind: SourceListKind, viewModel: ScraperSettingsViewModel) {
        self.kind = kind
        self._viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if viewModel.isLoading && viewModel.configs.isEmpty {
                        loadingView
                    } else if viewModel.configs.isEmpty {
                        EmptyStateView(
                            icon: kind.icon,
                            title: "No \(kind.title)",
                            subtitle: kind.subtitle,
                            actionTitle: "Add Source",
                            action: { activeSheet = .addSource }
                        )
                        .frame(minHeight: 400)
                    } else {
                        sourcesList
                    }

                    if let error = viewModel.errorMessage {
                        errorBanner(error)
                    }
                }
            }
            .refreshable { await viewModel.loadConfigsWithDeferredStats() }

            // Floating add button
            if !viewModel.configs.isEmpty {
                AddButton { activeSheet = .addSource }
                    .padding(Spacing.rowHorizontal)
            }
        }
        .background(Color.surfacePrimary)
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.loadConfigsWithDeferredStats() }
        .sheet(item: $activeSheet, onDismiss: {
            resetAddForm()
        }) { destination in
            switch destination {
            case .addSource:
                addSourceSheet
            case .sourceDetail(let config):
                SourceDetailSheet(viewModel: viewModel, config: config)
            }
        }
    }

    // MARK: - Loading View

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading sources…")
                .font(.appSubheadline)
                .foregroundStyle(Color.onSurfaceSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 100)
    }

    // MARK: - Sources List

    private var sourcesList: some View {
        ForEach(viewModel.configs) { config in
            VStack(spacing: 0) {
                SourceRow(
                    name: config.displayName ?? config.feedURL ?? (kind == .feed ? "Feed" : "Podcast"),
                    url: config.feedURL,
                    type: config.scraperType,
                    isActive: config.isActive,
                    stats: config.stats
                )
                .onTapGesture { activeSheet = .sourceDetail(config) }

                if config.id != viewModel.configs.last?.id {
                    RowDivider()
                }
            }

        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(Color.statusDestructive)
            Text(error)
                .font(.appCaption)
                .foregroundStyle(Color.onSurfaceSecondary)
            Spacer(minLength: 8)
            Button("Try again") {
                Task { await viewModel.loadConfigsWithDeferredStats() }
            }
            .font(.appCaption.weight(.semibold))
            .accessibilityIdentifier("\(kind.prefix).error.retry")
        }
        .padding()
        .accessibilityIdentifier("\(kind.prefix).error")
    }

    // MARK: - Add Source Sheet

    private var addSourceSheet: some View {
        EditorialSheetContainer(fallbackHeight: kind == .feed ? 350 : 340) {
            VStack(alignment: .leading, spacing: 14) {
                Text(kind == .feed ? "Add feed source" : "Add podcast source")
                    .font(.appTitle3)
                    .foregroundStyle(Color.onSurface)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("\(kind.prefix).add.sheet")
                    .padding(.top, 22)

                if kind == .feed {
                    sourceTypeSegmentPicker
                }

                VStack(spacing: 10) {
                    sheetTextField(
                        placeholder: kind == .feed ? "Feed URL" : "Podcast feed URL",
                        text: $newFeedURL,
                        keyboardType: .URL,
                        autocapitalize: false,
                        accessibilityLabel: kind == .feed ? "Feed URL" : "Podcast feed URL"
                    )

                    sheetTextField(
                        placeholder: "Name (optional)",
                        text: $newFeedName,
                        accessibilityLabel: "Name, optional"
                    )

                    if kind == .podcast {
                        sheetTextField(
                            placeholder: "Episode limit (1–100, optional)",
                            text: $newLimit,
                            keyboardType: .numberPad,
                            accessibilityLabel: "Episode limit, optional"
                        )
                    }
                }

                if let addSourceError {
                    Text(addSourceError)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.statusDestructive)
                }

                VStack(spacing: 4) {
                    EditorialSheetPrimaryButton(
                        title: isAddingSource ? "Adding…" : "Add source",
                        disabled: isAddingSource || newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        accessibilityIdentifier: "\(kind.prefix).add.submit"
                    ) {
                        Task { await submitAddSource() }
                    }

                    EditorialSheetCancelButton(
                        disabled: isAddingSource,
                        accessibilityIdentifier: "\(kind.prefix).add.cancel"
                    ) {
                        resetAddForm()
                        activeSheet = nil
                    }
                }
            }
            .padding(.horizontal, Spacing.appHorizontalMargin)
            .padding(.bottom, 20)
        }
        .disabled(isAddingSource)
        .interactiveDismissDisabled(isAddingSource)
    }

    private var sourceTypeSegmentPicker: some View {
        HStack(spacing: 2) {
            ForEach(feedTypeOptions) { option in
                let isSelected = newFeedType == option.value
                Button {
                    newFeedType = option.value
                } label: {
                    Text(option.title)
                        .font(.appSubheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.onSurface : Color.onSurfaceSecondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(
                            isSelected ? Color.surfaceTertiary : Color.clear,
                            in: RoundedRectangle(cornerRadius: CornerRadius.nestedControl, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Color.surfaceSecondary,
            in: RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .stroke(Color.outlineVariant, lineWidth: 1)
        )
    }

    private func sheetTextField(
        placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType = .default,
        autocapitalize: Bool = true,
        accessibilityLabel: String
    ) -> some View {
        TextField(
            accessibilityLabel,
            text: text,
            prompt: Text(placeholder).foregroundStyle(Color.onSurfaceTertiary)
        )
        .font(.appControl)
        .foregroundStyle(Color.onSurface)
        .keyboardType(keyboardType)
        .textInputAutocapitalization(autocapitalize ? .words : .never)
        .autocorrectionDisabled(!autocapitalize)
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .fill(Color.surfacePrimary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CornerRadius.control, style: .continuous)
                .stroke(Color.outlineVariant, lineWidth: 1)
        )
        .accessibilityLabel(accessibilityLabel)
    }

    @MainActor
    private func submitAddSource() async {
        guard !isAddingSource else { return }

        addSourceError = nil
        let trimmedLimit = newLimit.trimmingCharacters(in: .whitespacesAndNewlines)
        let limitValue = Int(trimmedLimit)
        if kind == .podcast && !trimmedLimit.isEmpty && limitValue == nil {
            addSourceError = "Limit must be a number between 1 and 100"
            return
        }
        if let limitValue, !(1...100).contains(limitValue) {
            addSourceError = "Limit must be between 1 and 100"
            return
        }
        isAddingSource = true
        defer { isAddingSource = false }

        let trimmedName = newFeedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let didAdd = await viewModel.addConfig(
            scraperType: kind == .feed ? newFeedType : APIScraperType.podcast_rss.rawValue,
            displayName: trimmedName.isEmpty ? nil : trimmedName,
            feedURL: newFeedURL.trimmingCharacters(in: .whitespacesAndNewlines),
            limit: kind == .podcast ? limitValue : nil
        )

        guard didAdd else {
            addSourceError = "Couldn’t add source. Check the URL and try again."
            return
        }

        resetAddForm()
        activeSheet = nil
    }

    private func resetAddForm() {
        newFeedURL = ""
        newFeedName = ""
        newFeedType = APIScraperType.substack.rawValue
        newLimit = ""
        addSourceError = nil
    }

}
