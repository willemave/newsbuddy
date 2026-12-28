import UIKit
import XCTest
@testable import newsly

final class ImageCacheServiceTests: XCTestCase {
    override func tearDown() {
        ImageCacheURLProtocol.requestHandler = nil
        super.tearDown()
    }

    func testConcurrentSizeVariantsShareOneRawDownload() async throws {
        let fixture = makePNGData()
        let requests = LockedRequestMetrics()
        ImageCacheURLProtocol.requestHandler = { request in
            requests.beginRequest()
            defer { requests.endRequest() }
            Thread.sleep(forTimeInterval: 0.1)
            return Self.response(for: request, data: fixture)
        }

        let (cache, session, directory) = try makeCache()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let url = URL(string: "https://images.example.test/shared.png")!

        async let small = cache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)
        async let large = cache.image(for: url, downloadIfMissing: true, targetPixelSize: 768)
        let images = await (small, large)

        XCTAssertNotNil(images.0)
        XCTAssertNotNil(images.1)
        XCTAssertEqual(requests.snapshot.requestCount, 1)
    }

    func testStableIdentifierReusesImageAcrossRotatingSignedURLs() async throws {
        let fixture = makePNGData()
        let requests = LockedRequestMetrics()
        ImageCacheURLProtocol.requestHandler = { request in
            requests.beginRequest()
            defer { requests.endRequest() }
            return Self.response(for: request, data: fixture)
        }

        let (cache, session, directory) = try makeCache()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let firstURL = URL(string: "https://images.example.test/signed/first/thumbnail.png")!
        let refreshedURL = URL(
            string: "https://images.example.test/signed/refreshed/thumbnail.png"
        )!
        let cacheIdentifier = "learning-deck:41:attempt:82"

        let first = await cache.image(
            for: firstURL,
            downloadIfMissing: true,
            targetPixelSize: 128,
            cacheIdentifier: cacheIdentifier
        )
        let refreshed = await cache.image(
            for: refreshedURL,
            downloadIfMissing: true,
            targetPixelSize: 128,
            cacheIdentifier: cacheIdentifier
        )

        XCTAssertNotNil(first)
        XCTAssertNotNil(refreshed)
        XCTAssertTrue(first === refreshed)
        XCTAssertEqual(requests.snapshot.requestCount, 1)

        let smaller = await cache.image(
            for: refreshedURL,
            targetPixelSize: 64,
            cacheIdentifier: cacheIdentifier
        )
        XCTAssertNotNil(smaller)
        XCTAssertFalse(first === smaller)
    }

    func testDecodedImageIsAvailableSynchronously() async throws {
        let fixture = makePNGData()
        ImageCacheURLProtocol.requestHandler = { Self.response(for: $0, data: fixture) }
        let (cache, session, directory) = try makeCache()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let url = URL(string: "https://images.example.test/first-frame.png")!

        XCTAssertNil(cache.cachedImage(for: url, targetPixelSize: 256))
        let loaded = await cache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)

        XCTAssertNotNil(loaded)
        XCTAssertTrue(cache.cachedImage(for: url, targetPixelSize: 256) === loaded)
        XCTAssertNil(cache.cachedImage(for: url, targetPixelSize: 512))
    }

    func testUndecodableSuccessBodyIsNotPersistedAndIsRefetched() async throws {
        let fixture = makePNGData()
        let requests = LockedRequestMetrics()
        let servesImage = LockedFlag()
        ImageCacheURLProtocol.requestHandler = { request in
            requests.beginRequest()
            defer { requests.endRequest() }
            let body = servesImage.value ? fixture : Data("<html>captive portal</html>".utf8)
            return Self.response(for: request, data: body)
        }

        let (cache, session, directory) = try makeCache()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let url = URL(string: "https://images.example.test/portal.png")!

        let first = await cache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)
        XCTAssertNil(first)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)

        servesImage.value = true
        let second = await cache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)
        XCTAssertNotNil(second)
        XCTAssertEqual(requests.snapshot.requestCount, 2)
    }

    func testCorruptDiskEntryIsRefetchedOnFirstLookup() async throws {
        let fixture = makePNGData()
        let requests = LockedRequestMetrics()
        ImageCacheURLProtocol.requestHandler = { request in
            requests.beginRequest()
            defer { requests.endRequest() }
            return Self.response(for: request, data: fixture)
        }

        let (cache, session, directory) = try makeCache()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        let url = URL(string: "https://images.example.test/corrupt.png")!
        let initial = await cache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)
        XCTAssertNotNil(initial)
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )
        let file = try XCTUnwrap(entries.first)
        // Preserve the PNG signature and IHDR, without any pixel data.
        try Data(fixture.prefix(33)).write(to: file, options: .atomic)

        let freshCache = ImageCacheService(
            session: session, cacheDirectory: directory, schedulesInitialCleanup: false
        )
        let recovered = await freshCache.image(for: url, downloadIfMissing: true, targetPixelSize: 256)

        XCTAssertNotNil(recovered)
        XCTAssertEqual(requests.snapshot.requestCount, 2)
        XCTAssertEqual(try Data(contentsOf: file), fixture)
    }

    func testTargetPixelSizeUsesStableBuckets() {
        XCTAssertNil(ImageRequestSizing.targetPixelSize(for: nil, scale: 2))
        XCTAssertEqual(
            ImageRequestSizing.targetPixelSize(
                for: CGSize(width: 100, height: 100),
                scale: 2
            ),
            256
        )
        XCTAssertEqual(
            ImageRequestSizing.targetPixelSize(
                for: CGSize(width: 101, height: 100),
                scale: 2
            ),
            256
        )
        XCTAssertEqual(
            ImageRequestSizing.targetPixelSize(
                for: CGSize(width: 129, height: 100),
                scale: 2
            ),
            384
        )
    }

    private func makeCache() throws -> (ImageCacheService, URLSession, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageCacheURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return (
            ImageCacheService(
                session: session,
                cacheDirectory: directory,
                schedulesInitialCleanup: false
            ),
            session,
            directory
        )
    }

    private func makePNGData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        return renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private static func response(
        for request: URLRequest,
        data: Data
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "image/png"]
        )!
        return (response, data)
    }
}

private final class ImageCacheURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            XCTFail("Missing image request handler")
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedRequestMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var requestCount = 0
    private var concurrentCount = 0
    private var peakConcurrentCount = 0

    var snapshot: (requestCount: Int, peakConcurrentCount: Int) {
        lock.withLock {
            (requestCount, peakConcurrentCount)
        }
    }

    func beginRequest() {
        lock.withLock {
            requestCount += 1
            concurrentCount += 1
            peakConcurrentCount = max(peakConcurrentCount, concurrentCount)
        }
    }

    func endRequest() {
        lock.withLock {
            concurrentCount -= 1
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}
