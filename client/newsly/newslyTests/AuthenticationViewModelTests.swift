import AuthenticationServices
import Foundation
import XCTest
@testable import newsly

@MainActor
private func makeRuntime(
    lifecycle: AppLifecycle? = nil,
    authenticationController: AuthenticationController
) -> AppRuntime {
    AppRuntime(
        dependencies: AppRuntime.Dependencies(
            lifecycle: lifecycle ?? AppLifecycle(),
            authenticationController: authenticationController,
            makeAuthenticatedSession: { _ in
                fatalError("Authentication restoration tests do not construct presentation state")
            }
        )
    )
}

@MainActor
final class AuthenticationViewModelTests: XCTestCase {
    func testCachedIdentityPublishesBeforeRemoteValidationCompletes() async {
        let cachedUser = makeUser(fullName: "Cached")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let gate = AuthenticationTestGate()
        let service = AuthenticationTestService(
            currentUserResult: .success(makeUser(fullName: "Validated")),
            currentUserGate: gate
        )

        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        XCTAssertEqual(viewModel.authState, .authenticated(cachedUser))

        await gate.open()
        await waitUntil {
            viewModel.authState == .authenticated(self.makeUser(fullName: "Validated"))
        }
    }

    func testTransientValidationFailureRetainsMatchingCachedIdentity() async {
        let cachedUser = makeUser(fullName: "Cached")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let service = AuthenticationTestService(
            currentUserResult: .failure(
                AuthError.networkError(URLError(.notConnectedToInternet))
            )
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { viewModel.errorMessage != nil }

        XCTAssertEqual(viewModel.authState, .authenticated(cachedUser))
        XCTAssertEqual(service.logoutCount, 0)
        XCTAssertEqual(cache.clearCount, 0)
    }

    func testTransientValidationFailureWithoutCachedIdentityStaysRestoring() async {
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(
                AuthError.networkError(URLError(.notConnectedToInternet))
            )
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { viewModel.errorMessage != nil }

        XCTAssertEqual(viewModel.authState, .loading)
        XCTAssertEqual(service.logoutCount, 0)
        XCTAssertEqual(cache.clearCount, 0)
    }

    func testTimezoneReportPublishesChangedZoneOnlyOnce() async {
        let initial = makeUser(fullName: "Reader")
        let updated = makeUser(
            fullName: "Reader",
            timezone: "America/Los_Angeles",
            timezoneRevision: 1
        )
        let service = AuthenticationTestService(currentUserResult: .success(initial))
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: AuthenticationTestTokenStore(
                accessToken: "access",
                refreshToken: "refresh",
                userID: initial.id
            ),
            userCache: AuthenticationTestUserCache(user: nil)
        )
        await waitUntil { viewModel.authState == .authenticated(initial) }
        await waitUntil { service.timezoneUpdates.count == 1 }
        await Task.yield()
        service.resetTimezoneUpdates()
        service.setCurrentUserResult(.success(updated))

        viewModel.reportCurrentTimezoneIfNeeded("America/Los_Angeles")

        await waitUntil { viewModel.authState == .authenticated(updated) }
        XCTAssertEqual(service.timezoneUpdates.count, 1)
        XCTAssertEqual(service.timezoneUpdates.first?.timezone, "America/Los_Angeles")
        XCTAssertEqual(service.timezoneUpdates.first?.revision, 0)

        viewModel.reportCurrentTimezoneIfNeeded("America/Los_Angeles")
        try? await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertEqual(service.timezoneUpdates.count, 1)
    }

    func testTimezoneConflictRefreshesAndDefersRetryUntilNextActivation() async {
        let initial = makeUser(
            fullName: "Reader",
            timezone: "America/Los_Angeles",
            timezoneRevision: 2
        )
        let refreshed = makeUser(
            fullName: "Reader",
            timezone: "America/Los_Angeles",
            timezoneRevision: 3
        )
        let updated = makeUser(
            fullName: "Reader",
            timezone: "Europe/Helsinki",
            timezoneRevision: 4
        )
        let service = AuthenticationTestService(
            currentUserResult: .success(initial)
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: AuthenticationTestTokenStore(
                accessToken: "access",
                refreshToken: "refresh",
                userID: initial.id
            ),
            userCache: AuthenticationTestUserCache(user: nil)
        )
        await waitUntil { viewModel.authState == .authenticated(initial) }
        await waitUntil { service.timezoneUpdates.count == 1 }
        await Task.yield()
        service.resetTimezoneUpdates()
        service.setCurrentUserResult(.success(refreshed))
        service.setTimezoneUpdateResults([
            .failure(AuthError.serverError(statusCode: 409, message: "stale")),
            .success(updated)
        ])

        viewModel.reportCurrentTimezoneIfNeeded("Europe/Helsinki")

        await waitUntil { viewModel.authState == .authenticated(refreshed) }
        XCTAssertEqual(service.timezoneUpdates.map(\.revision), [2])
        await Task.yield()

        viewModel.reportCurrentTimezoneIfNeeded("Europe/Helsinki")

        await waitUntil { viewModel.authState == .authenticated(updated) }
        XCTAssertEqual(service.timezoneUpdates.map(\.revision), [2, 3])
    }

    func testRejectedTimezoneIsNotRepeatedWhileIdentifierIsUnchanged() async {
        let initial = makeUser(fullName: "Reader")
        let service = AuthenticationTestService(
            currentUserResult: .success(initial)
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: AuthenticationTestTokenStore(
                accessToken: "access",
                refreshToken: "refresh",
                userID: initial.id
            ),
            userCache: AuthenticationTestUserCache(user: nil)
        )
        await waitUntil { viewModel.authState == .authenticated(initial) }
        await waitUntil { service.timezoneUpdates.count == 1 }
        await Task.yield()
        service.resetTimezoneUpdates()
        service.setTimezoneUpdateResults([
            .failure(AuthError.serverError(statusCode: 422, message: "invalid timezone"))
        ])

        viewModel.reportCurrentTimezoneIfNeeded("Unsupported/Zone")
        await waitUntil { service.timezoneUpdates.count == 1 }
        await Task.yield()
        viewModel.reportCurrentTimezoneIfNeeded("Unsupported/Zone")
        try? await Task.sleep(nanoseconds: 5_000_000)

        XCTAssertEqual(service.timezoneUpdates.count, 1)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testUnavailableCredentialStorageDoesNotClearOrValidateSession() {
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated)
        )

        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache,
            credentialStorage: AuthenticationUnavailableCredentialStorage()
        )

        XCTAssertEqual(viewModel.authState, .loading)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(service.currentUserCount, 0)
        XCTAssertEqual(service.logoutCount, 0)
        XCTAssertEqual(cache.clearCount, 0)
    }

    func testWarmActivationRetriesUnavailableCredentialRestoration() async {
        let user = makeUser(fullName: "Recovered")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(currentUserResult: .success(user))
        let storage = AuthenticationUnavailableCredentialStorage()
        let controller = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache,
            credentialStorage: storage
        )
        let runtime = makeRuntime(authenticationController: controller)

        runtime.record(.active)
        XCTAssertEqual(controller.authState, .loading)
        XCTAssertEqual(service.currentUserCount, 0)

        storage.makeAvailable()
        runtime.record(.background)
        runtime.record(.active)

        await waitUntil { controller.authState == .authenticated(user) }
        XCTAssertEqual(service.currentUserCount, 1)
        XCTAssertNil(controller.errorMessage)
    }

    func testWarmActivationRetriesConnectivityRestorationFailure() async {
        let user = makeUser(fullName: "Recovered")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(
                AuthError.networkError(URLError(.notConnectedToInternet))
            )
        )
        let lifecycle = AppLifecycle()
        lifecycle.record(.active)
        let controller = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )
        let runtime = makeRuntime(
            lifecycle: lifecycle,
            authenticationController: controller
        )

        await waitUntil { controller.errorMessage != nil }
        XCTAssertEqual(controller.authState, .loading)
        service.setCurrentUserResult(.success(user))

        runtime.record(.background)
        runtime.record(.active)

        await waitUntil { controller.authState == .authenticated(user) }
        XCTAssertEqual(service.currentUserCount, 2)
        XCTAssertNil(controller.errorMessage)
    }

    func testTerminalAuthenticationRejectionClearsCachedIdentity() async {
        let cachedUser = makeUser(fullName: "Cached")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "stale",
            refreshToken: "expired-refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let service = AuthenticationTestService(
            currentUserResult: .failure(ClientFailure.authenticationExpired)
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { viewModel.authState == .unauthenticated }
        await waitUntil { service.logoutCount == 1 }

        XCTAssertEqual(service.logoutCount, 1)
        XCTAssertEqual(cache.clearCount, 1)
    }

    func testSuccessfulValidationReplacesCachedIdentity() async {
        let cachedUser = makeUser(fullName: "Cached")
        let validatedUser = makeUser(fullName: "Validated")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let service = AuthenticationTestService(currentUserResult: .success(validatedUser))
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { viewModel.authState == .authenticated(validatedUser) }

        XCTAssertEqual(cache.savedUsers, [validatedUser])
    }

    func testStaleCurrentUserSuccessCannotRestoreAfterLogout() async {
        let cachedUser = makeUser(fullName: "Cached")
        let staleUser = makeUser(fullName: "Stale validation")
        let gate = AuthenticationTestGate()
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let service = AuthenticationTestService(
            currentUserResult: .success(staleUser),
            currentUserGate: gate
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { service.currentUserCount == 1 }
        viewModel.logout()
        XCTAssertEqual(viewModel.authState, .unauthenticated)
        await gate.open()
        await waitUntil { service.logoutCount == 1 }
        await Task.yield()

        XCTAssertEqual(viewModel.authState, .unauthenticated)
        XCTAssertTrue(cache.savedUsers.isEmpty)
    }

    func testExplicitLogoutSurfacesSecureCredentialDeletionFailure() async {
        let user = makeUser(fullName: "Reader")
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated),
            explicitLogoutResult: .failed
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )
        viewModel.updateUser(user)

        viewModel.logout()

        await waitUntil { viewModel.errorMessage != nil }
        XCTAssertEqual(viewModel.authState, .unauthenticated)
        XCTAssertEqual(
            viewModel.errorMessage,
            "Secure sign-in cleanup did not finish. Please try signing out again."
        )
    }

    func testStaleCurrentUserSuccessCannotReplaceNewAccountState() async {
        let cachedUser = makeUser(fullName: "Cached")
        let staleUser = makeUser(fullName: "Stale validation")
        let replacementUser = makeUser(fullName: "Replacement", id: 84)
        let gate = AuthenticationTestGate()
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: "access",
            refreshToken: "refresh",
            userID: cachedUser.id
        )
        let cache = AuthenticationTestUserCache(user: cachedUser)
        let service = AuthenticationTestService(
            currentUserResult: .success(staleUser),
            currentUserGate: gate
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        await waitUntil { service.currentUserCount == 1 }
        viewModel.updateUser(replacementUser)
        await gate.open()
        await Task.yield()

        XCTAssertEqual(viewModel.authState, .authenticated(replacementUser))
        XCTAssertEqual(cache.savedUsers, [replacementUser])
    }

    func testSignInKeepsTheLandingUntilAppleAnswersAndCancelReturnsToIt() async {
        let signInGate = AuthenticationTestGate()
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated),
            signInResult: .failure(ASAuthorizationError(.canceled)),
            signInGate: signInGate
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: AuthenticationTestTokenStore(accessToken: nil, refreshToken: nil, userID: nil),
            userCache: AuthenticationTestUserCache(user: nil)
        )
        XCTAssertEqual(viewModel.authState, .unauthenticated)

        viewModel.signInWithApple()
        await waitUntil { service.signInCount == 1 }
        // Launch restoration uses `.loading`, which replaces the landing; sign-in must not.
        XCTAssertEqual(viewModel.authState, .signingIn)

        await signInGate.open()
        await waitUntil { viewModel.authState == .unauthenticated }
        XCTAssertNil(viewModel.errorMessage)
    }

    #if DEBUG
    func testDebugAccountSwitchFromInsideTheAppShowsLoadingNotTheLanding() async {
        let user = makeUser(fullName: "Signed in")
        let service = AuthenticationTestService(currentUserResult: .success(user))
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: AuthenticationTestTokenStore(accessToken: "access", refreshToken: "refresh", userID: user.id),
            userCache: AuthenticationTestUserCache(user: user)
        )
        await waitUntil { viewModel.authState == .authenticated(user) }

        viewModel.startDebugSession(userID: 7)

        XCTAssertEqual(viewModel.authState, .loading)
    }
    #endif

    func testStaleSignInSuccessCannotReauthenticateAfterLogout() async {
        let signedInUser = makeUser(fullName: "Late sign in")
        let signInGate = AuthenticationTestGate()
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated),
            signInResult: .success(AuthSession(user: signedInUser, isNewUser: false)),
            signInGate: signInGate
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )

        viewModel.signInWithApple()
        await waitUntil { service.signInCount == 1 }
        viewModel.logout()
        await signInGate.open()
        await waitUntil { service.logoutCount == 1 }
        await Task.yield()

        XCTAssertEqual(viewModel.authState, .unauthenticated)
        XCTAssertTrue(cache.savedUsers.isEmpty)
    }

    func testOldTerminalEventDoesNotLogOutNewCredentialState() async {
        let newUser = makeUser(fullName: "New account", id: 84)
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated),
            terminalLogoutResult: .noLongerCurrent
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )
        viewModel.updateUser(newUser)

        viewModel.handleTerminalCredentialEvent(
            CredentialTerminalEvent(generation: "old-generation", userID: 42)
        )
        await waitUntil { service.logoutCount == 1 }

        XCTAssertEqual(viewModel.authState, .authenticated(newUser))
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(cache.clearCount, 1)
        XCTAssertEqual(
            service.logoutEvents,
            [CredentialTerminalEvent(generation: "old-generation", userID: 42)]
                as [CredentialTerminalEvent?]
        )
    }

    func testCurrentTerminalEventStillLogsOutAfterProfileUpdate() async {
        let initialUser = makeUser(fullName: "Initial")
        let updatedUser = makeUser(fullName: "Updated profile")
        let logoutGate = AuthenticationTestGate()
        let tokenStore = AuthenticationTestTokenStore(
            accessToken: nil,
            refreshToken: nil,
            userID: nil
        )
        let cache = AuthenticationTestUserCache(user: nil)
        let service = AuthenticationTestService(
            currentUserResult: .failure(AuthError.notAuthenticated),
            logoutGate: logoutGate,
            terminalLogoutResult: .ended
        )
        let viewModel = AuthenticationController(
            authService: service,
            tokenStore: tokenStore,
            userCache: cache
        )
        viewModel.updateUser(initialUser)

        viewModel.handleTerminalCredentialEvent(
            CredentialTerminalEvent(generation: "current-generation", userID: initialUser.id)
        )
        await waitUntil { service.logoutCount == 1 }
        viewModel.updateUser(updatedUser)
        await logoutGate.open()
        await waitUntil { viewModel.authState == .unauthenticated }

        XCTAssertEqual(viewModel.authState, .unauthenticated)
        XCTAssertNil(cache.loadConfirmed())
    }

    private func waitUntil(
        attempts: Int = 200,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<attempts {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("Condition was not satisfied before timeout")
    }

    private func makeUser(
        fullName: String,
        id: Int = 42,
        timezone: String? = nil,
        timezoneRevision: Int = 0
    ) -> User {
        User(
            id: id,
            appleId: "apple-\(id)",
            email: "reader@example.com",
            fullName: fullName,
            twitterUsername: nil,
            hasXBookmarkSync: false,
            isAdmin: false,
            isActive: true,
            hasCompletedOnboarding: true,
            hasCompletedNewUserTutorial: true,
            timezone: timezone,
            timezoneRevision: timezoneRevision,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_001)
        )
    }
}

actor AuthenticationTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

final class AuthenticationTestService: AuthenticationServicing, @unchecked Sendable {
    private let lock = NSLock()
    private var currentUserResult: Result<User, Error>
    private let currentUserGate: AuthenticationTestGate?
    private let signInResult: Result<AuthSession, Error>
    private let signInGate: AuthenticationTestGate?
    private let logoutGate: AuthenticationTestGate?
    private let explicitLogoutResult: CredentialSessionEndResult
    private let terminalLogoutResult: CredentialSessionEndResult
    private var timezoneUpdateResults: [Result<User, Error>]
    private var recordedLogoutCount = 0
    private var recordedCurrentUserCount = 0
    private var recordedSignInCount = 0
    private var recordedTimezoneUpdates: [(timezone: String, revision: Int)] = []
    private var recordedLogoutEvents: [CredentialTerminalEvent?] = []

    init(
        currentUserResult: Result<User, Error>,
        currentUserGate: AuthenticationTestGate? = nil,
        signInResult: Result<AuthSession, Error> = .failure(AuthError.appleSignInFailed),
        signInGate: AuthenticationTestGate? = nil,
        logoutGate: AuthenticationTestGate? = nil,
        explicitLogoutResult: CredentialSessionEndResult = .ended,
        terminalLogoutResult: CredentialSessionEndResult = .ended,
        timezoneUpdateResults: [Result<User, Error>] = []
    ) {
        self.currentUserResult = currentUserResult
        self.currentUserGate = currentUserGate
        self.signInResult = signInResult
        self.signInGate = signInGate
        self.logoutGate = logoutGate
        self.explicitLogoutResult = explicitLogoutResult
        self.terminalLogoutResult = terminalLogoutResult
        self.timezoneUpdateResults = timezoneUpdateResults
    }

    var logoutCount: Int { lock.withLock { recordedLogoutCount } }
    var currentUserCount: Int { lock.withLock { recordedCurrentUserCount } }
    var signInCount: Int { lock.withLock { recordedSignInCount } }
    var timezoneUpdates: [(timezone: String, revision: Int)] {
        lock.withLock { recordedTimezoneUpdates }
    }
    var logoutEvents: [CredentialTerminalEvent?] {
        lock.withLock { recordedLogoutEvents }
    }

    @MainActor
    func signInWithApple() async throws -> AuthSession {
        lock.withLock { recordedSignInCount += 1 }
        if let signInGate {
            await signInGate.wait()
        }
        return try signInResult.get()
    }

    func logout(
        matching event: CredentialTerminalEvent?
    ) async -> CredentialSessionEndResult {
        lock.withLock {
            recordedLogoutCount += 1
            recordedLogoutEvents.append(event)
        }
        if let logoutGate {
            await logoutGate.wait()
        }
        return event == nil ? explicitLogoutResult : terminalLogoutResult
    }

    func getCurrentUser() async throws -> User {
        let result = lock.withLock {
            recordedCurrentUserCount += 1
            return currentUserResult
        }
        if let currentUserGate {
            await currentUserGate.wait()
        }
        return try result.get()
    }

    func updateCurrentUserTimezone(_ timezone: String, revision: Int) async throws -> User {
        let result = lock.withLock {
            recordedTimezoneUpdates.append((timezone, revision))
            if timezoneUpdateResults.isEmpty {
                return currentUserResult
            }
            return timezoneUpdateResults.removeFirst()
        }
        return try result.get()
    }

    func updateReadingExperience(_ readingExperience: ReadingExperience) async throws -> User {
        let current = try lock.withLock { currentUserResult }.get()
        return User(
            id: current.id,
            appleId: current.appleId,
            email: current.email,
            fullName: current.fullName,
            twitterUsername: current.twitterUsername,
            hasXBookmarkSync: current.hasXBookmarkSync,
            isAdmin: current.isAdmin,
            isActive: current.isActive,
            hasCompletedOnboarding: current.hasCompletedOnboarding,
            hasCompletedNewUserTutorial: current.hasCompletedNewUserTutorial,
            readingExperience: readingExperience,
            timezone: current.timezone,
            timezoneRevision: current.timezoneRevision,
            createdAt: current.createdAt,
            updatedAt: current.updatedAt
        )
    }

    func setCurrentUserResult(_ result: Result<User, Error>) {
        lock.withLock { currentUserResult = result }
    }

    func setTimezoneUpdateResults(_ results: [Result<User, Error>]) {
        lock.withLock { timezoneUpdateResults = results }
    }

    func resetTimezoneUpdates() {
        lock.withLock { recordedTimezoneUpdates.removeAll() }
    }

    #if DEBUG
    @MainActor
    func createDebugSession(
        userId: Int?,
        hasCompletedOnboarding: Bool?,
        hasCompletedNewUserTutorial: Bool?
    ) async throws -> AuthSession {
        throw AuthError.appleSignInFailed
    }
    #endif
}

private final class AuthenticationUnavailableCredentialStorage: CredentialMaterialStoring {
    private let lock = NSLock()
    private var unavailable = true

    func readEnvelope() -> CredentialStoreRead<CredentialEnvelope> {
        lock.withLock { unavailable ? .unavailable : .missing }
    }

    func readLegacyMaterial() -> CredentialStoreRead<LegacyCredentialMaterial> {
        lock.withLock {
            unavailable
                ? .unavailable
                : .value(
                    LegacyCredentialMaterial(
                        accessToken: "recovered-access",
                        refreshToken: "recovered-refresh"
                    )
                )
        }
    }

    func readPendingPublication() -> CredentialStoreRead<CredentialPublication> {
        lock.withLock { unavailable ? .unavailable : .missing }
    }

    func publishEnvelopeAndLegacy(_ envelope: CredentialEnvelope) throws {
        _ = envelope
        throw CredentialStorageError.unavailable
    }

    func completePendingPublication(_ publication: CredentialPublication) throws {
        _ = publication
        throw CredentialStorageError.unavailable
    }

    func publishLegacy(_ tokens: CredentialTokens) throws {
        _ = tokens
        throw CredentialStorageError.unavailable
    }

    func deleteCredentialMaterial() {}

    func makeAvailable() {
        lock.withLock { unavailable = false }
    }
}

final class AuthenticationTestTokenStore: AuthTokenStore {
    private let lock = NSLock()
    private var storage: [KeychainManager.KeychainKey: String] = [:]

    init(accessToken: String?, refreshToken: String?, userID: Int?) {
        storage[.accessToken] = accessToken
        storage[.refreshToken] = refreshToken
        storage[.userId] = userID.map(String.init)
    }

    func getToken(key: KeychainManager.KeychainKey) -> String? {
        lock.withLock { storage[key] }
    }

    func saveToken(_ token: String, key: KeychainManager.KeychainKey) {
        lock.withLock { storage[key] = token }
    }

    func deleteToken(key: KeychainManager.KeychainKey) {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }

    func clearAll() {
        lock.withLock { storage.removeAll() }
    }
}

final class AuthenticationTestUserCache: AuthenticatedUserCaching {
    private var user: User?
    private(set) var savedUsers: [User] = []
    private(set) var clearCount = 0

    init(user: User?) {
        self.user = user
    }

    func loadConfirmed() -> User? {
        user
    }

    func load(userID: Int) -> User? {
        guard user?.id == userID else { return nil }
        return user
    }

    func save(_ user: User) {
        self.user = user
        savedUsers.append(user)
    }

    func clear() {
        user = nil
        clearCount += 1
    }
}
