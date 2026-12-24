import XCTest
@testable import newsly

final class ChatModelProviderTests: XCTestCase {
    func testSelectableProvidersIncludeOnlyOpenAIAndAnthropic() {
        XCTAssertEqual(ChatModelProvider.selectableProviders, [.openai, .anthropic])
        XCTAssertFalse(ChatModelProvider.selectableProviders.contains(.deep_research))
    }

    func testHistoricalDeepResearchProviderRemainsDecodable() throws {
        let provider = try JSONDecoder().decode(
            ChatModelProvider.self,
            from: Data(#""deep_research""#.utf8)
        )
        XCTAssertEqual(provider, .deep_research)
        XCTAssertEqual(provider.displayName, "Deep Research")
    }

    func testTweetProvidersUseSharedSelectableProviders() {
        XCTAssertEqual(
            ChatModelProvider.tweetProviders,
            ChatModelProvider.selectableProviders
        )
    }

    func testHistoricalResearchSessionsRemainReadOnlyForEveryMarker() {
        let sessions: [ChatSessionSummary] = [
            .fixture(sessionType: " DEEP_RESEARCH "),
            .fixture(llmProvider: " Deep_Research\n"),
            .fixture(llmModel: "openai:o4-mini-deep-research"),
            .fixture(llmModel: " OPENAI:O4-MINI-DEEP-RESEARCH-2025-06-26 "),
            .fixture(llmModel: " DEEP_RESEARCH:o4-mini ")
        ]
        for session in sessions {
            XCTAssertTrue(session.isRetiredDeepResearch)
        }
        XCTAssertFalse(ChatSessionSummary.fixture().isRetiredDeepResearch)
    }

    func testGoogleIsNotDecodable() {
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                ChatModelProvider.self,
                from: Data(#""google""#.utf8)
            )
        )
    }

    func testOpenAIDefaultLabelUsesSol62() {
        XCTAssertEqual(ChatModelProvider.openai.chatDisplayName, "GPT-6.2 Sol")
        XCTAssertEqual(makeSession(model: "openai:gpt-6.2-sol").providerDisplayName, "GPT-6.2 Sol")
    }

    func testOpenAISessionLabelsPreserveLegacyModels() {
        XCTAssertEqual(makeSession(model: "openai:gpt-6.1-sol").providerDisplayName, "GPT-6.1 Sol")
        XCTAssertEqual(makeSession(model: "openai:gpt-6-sol").providerDisplayName, "GPT-6 Sol")
        XCTAssertEqual(makeSession(model: "openai:gpt-5.6-sol").providerDisplayName, "GPT-5.6 Sol")
        XCTAssertEqual(makeSession(model: "openai:gpt-5.6-terra").providerDisplayName, "GPT-5.6 Terra")
        XCTAssertEqual(makeSession(model: "openai:gpt-5.5").providerDisplayName, "GPT-5.5")
    }

    func testOpenRouterClaudeSessionsDisplayAsClaude() {
        let anthropicProviderSession = ChatSessionSummary.fixture(
            llmProvider: "anthropic",
            llmModel: "openrouter:anthropic/claude-opus-5.6"
        )
        let openRouterProviderSession = ChatSessionSummary.fixture(
            llmProvider: "openrouter",
            llmModel: "openrouter:anthropic/claude-sonnet-5.6"
        )
        XCTAssertEqual(anthropicProviderSession.providerDisplayName, "Claude")
        XCTAssertEqual(anthropicProviderSession.providerIconFallback, "cpu")
        XCTAssertFalse(anthropicProviderSession.isRetiredDirectModel)
        XCTAssertEqual(openRouterProviderSession.providerDisplayName, "Claude")
        XCTAssertEqual(openRouterProviderSession.providerIconFallback, "cpu")
        XCTAssertFalse(openRouterProviderSession.isRetiredDirectModel)
    }

    func testHistoricalDirectSessionsExposeDisplayLabelsAndAllowProviderSwitch() {
        let legacyAnthropic = ChatSessionSummary.fixture(
            llmProvider: "anthropic",
            llmModel: "anthropic:claude-opus-4-5-20251101"
        )
        let legacyGoogle = ChatSessionSummary.fixture(
            llmProvider: "google-gla",
            llmModel: "google-gla:gemini-3-pro-preview"
        )
        XCTAssertTrue(legacyAnthropic.isRetiredDirectModel)
        XCTAssertTrue(legacyGoogle.isRetiredDirectModel)
        XCTAssertEqual(legacyGoogle.providerDisplayName, "Gemini")
        XCTAssertEqual(legacyGoogle.providerIconFallback, "diamond")
    }

    @MainActor
    func testTweetSuggestionsDefaultProviderIsOpenAI() {
        let viewModel = TweetSuggestionsViewModel(
            contentService: ContentService(client: makeTestAPIClient()),
            twitterService: TwitterShareService.shared,
            transcriptionService: TestUnavailableSpeechTranscriber(),
            refreshTranscriptionAvailability: { false }
        )

        XCTAssertEqual(viewModel.selectedProvider, .openai)
    }

    private func makeSession(model: String) -> ChatSessionSummary {
        .fixture(
            title: nil,
            sessionType: nil,
            llmModel: model
        )
    }
}
