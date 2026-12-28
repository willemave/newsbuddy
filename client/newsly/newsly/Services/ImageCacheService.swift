//
//  ImageCacheService.swift
//  newsly
//
//  Created by Assistant on 12/23/25.
//

import Foundation
import UIKit
import CryptoKit
import ImageIO
import os.log

private let imageCacheLogger = Logger(subsystem: "com.newsly", category: "ImageCacheService")

/// Two-tier image caching service with memory (NSCache) and disk (FileManager) caching.
actor ImageCacheService {
    static let shared = ImageCacheService()
    
    // MARK: - Configuration
    
    private let maxDiskCacheSize: Int64 = 100 * 1024 * 1024 // 100MB
    private let maxCacheAge: TimeInterval = 7 * 24 * 60 * 60 // 7 days
    private let diskCleanupInterval: TimeInterval = 12 * 60 * 60 // 12 hours
    
    // MARK: - Private Properties
    
    /// NSCache is thread-safe, so memory hits need no actor hop and never wait behind decodes.
    private nonisolated(unsafe) let memoryCache: NSCache<NSString, UIImage>
    private let fileManager = FileManager.default
    private let session: URLSession
    private let cacheDirectory: URL
    private let decodeQueue: OperationQueue
    private var inFlightDiskReads: [String: Task<UIImage?, Never>] = [:]
    private var inFlightDownloads: [String: Task<UIImage?, Never>] = [:]
    private var inFlightDataDownloads: [String: Task<Data?, Never>] = [:]
    private var diskCleanupTask: Task<Void, Never>?
    private var lastDiskCleanupDate: Date?
    // MARK: - Initialization
    
    init(
        session: URLSession = .newslyDefault,
        cacheDirectory: URL? = nil,
        schedulesInitialCleanup: Bool = true
    ) {
        let memoryCache = NSCache<NSString, UIImage>()
        memoryCache.countLimit = 100 // Max 100 images in memory
        memoryCache.totalCostLimit = 50 * 1024 * 1024 // 50MB memory limit
        self.memoryCache = memoryCache
        self.session = session
        let decodeQueue = OperationQueue()
        decodeQueue.name = "com.newsly.image-decode"
        decodeQueue.qualityOfService = .userInitiated
        // Each decode holds a full-size bitmap; four at once bounds that memory.
        decodeQueue.maxConcurrentOperationCount = 4
        self.decodeQueue = decodeQueue

        // Set up cache directory
        let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDirectory = cacheDirectory
            ?? cachesDirectory.appendingPathComponent("ImageCache", isDirectory: true)
        
        // Create cache directory if needed
        do {
            try fileManager.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        } catch {
            imageCacheLogger.error(
                "Failed to create image cache directory | path=\(self.cacheDirectory.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
        }
        
        if schedulesInitialCleanup {
            Task {
                await scheduleDiskCleanupIfNeeded(reason: "init", force: true)
            }
        }
    }
    
    // MARK: - Public API

    /// An already decoded image, or nil. Never waits, so views can show it in their first frame.
    nonisolated func cachedImage(
        for url: URL,
        targetPixelSize: Int? = nil,
        cacheIdentifier: String? = nil
    ) -> UIImage? {
        memoryCache.object(
            forKey: memoryKey(
                for: url,
                targetPixelSize: targetPixelSize,
                cacheIdentifier: cacheIdentifier
            ) as NSString
        )
    }

    /// Return an image from cache, optionally downloading it once for all concurrent callers.
    nonisolated func image(
        for url: URL,
        downloadIfMissing: Bool = false,
        targetPixelSize: Int? = nil,
        cacheIdentifier: String? = nil
    ) async -> UIImage? {
        if let cached = cachedImage(
            for: url,
            targetPixelSize: targetPixelSize,
            cacheIdentifier: cacheIdentifier
        ) {
            return cached
        }

        let request = ImageRequest(
            url: url,
            targetPixelSize: targetPixelSize,
            memoryKey: memoryKey(
                for: url,
                targetPixelSize: targetPixelSize,
                cacheIdentifier: cacheIdentifier
            ),
            sourceKey: sourceCacheKey(for: url, cacheIdentifier: cacheIdentifier)
        )
        return await loadImage(for: request, downloadIfMissing: downloadIfMissing)
    }

    // MARK: - Private Methods

    private struct ImageRequest {
        let url: URL
        let targetPixelSize: Int?
        let memoryKey: String
        let sourceKey: String
    }

    private func loadImage(for request: ImageRequest, downloadIfMissing: Bool) async -> UIImage? {
        // A disk miss does not suspend, so joining or starting the download is atomic with it.
        if let stored = await storedImage(for: request) { return stored }
        guard downloadIfMissing else { return nil }
        return await downloadedImage(for: request)
    }

    private func storedImage(for request: ImageRequest) async -> UIImage? {
        if let image = memoryCache.object(forKey: request.memoryKey as NSString) { return image }
        if let task = inFlightDiskReads[request.memoryKey] { return await task.value }

        let fileURL = diskCacheURL(forSourceKey: request.sourceKey)
        guard hasFreshDiskEntry(at: fileURL) else { return nil }

        let task = Task { () -> UIImage? in
            let image = await onDecodeQueue {
                Self.readImage(at: fileURL, targetPixelSize: request.targetPixelSize)
            }
            if let image { storeInMemory(image, forKey: request.memoryKey) }
            return image
        }
        inFlightDiskReads[request.memoryKey] = task
        let image = await task.value
        inFlightDiskReads[request.memoryKey] = nil
        return image
    }

    private func downloadedImage(for request: ImageRequest) async -> UIImage? {
        if let image = memoryCache.object(forKey: request.memoryKey as NSString) { return image }
        if let task = inFlightDownloads[request.memoryKey] { return await task.value }

        let task = Task { await downloadAndStoreImage(for: request) }
        inFlightDownloads[request.memoryKey] = task
        let image = await task.value
        inFlightDownloads[request.memoryKey] = nil
        return image
    }

    private func downloadAndStoreImage(for request: ImageRequest) async -> UIImage? {
        // Coalesce the raw transfer across requested decode sizes.
        let transfer: Task<Data?, Never>
        let ownsTransfer: Bool
        if let inFlight = inFlightDataDownloads[request.sourceKey] {
            transfer = inFlight
            ownsTransfer = false
        } else {
            transfer = Task { await self.downloadData(for: request.url) }
            inFlightDataDownloads[request.sourceKey] = transfer
            ownsTransfer = true
        }
        // Released only after the bytes are on disk, so another size never downloads them again.
        defer {
            if ownsTransfer { inFlightDataDownloads[request.sourceKey] = nil }
        }

        guard let data = await transfer.value else { return nil }
        let image = await onDecodeQueue {
            Self.decodedImage(from: data, targetPixelSize: request.targetPixelSize)
        }
        guard let image else {
            imageCacheLogger.error(
                "Discarded undecodable image response | url=\(request.url.absoluteString, privacy: .public)"
            )
            return nil
        }
        storeInMemory(image, forKey: request.memoryKey)

        if ownsTransfer {
            let fileURL = diskCacheURL(forSourceKey: request.sourceKey)
            await onDecodeQueue { Self.write(data, to: fileURL) }
            scheduleDiskCleanupIfNeeded(reason: "write")
        }
        return image
    }

    /// Runs blocking file and decode work off the actor, a few images at a time.
    private func onDecodeQueue<Value>(_ work: @escaping () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            decodeQueue.addOperation { continuation.resume(returning: work()) }
        }
    }

    private nonisolated func memoryKey(
        for url: URL,
        targetPixelSize: Int?,
        cacheIdentifier: String?
    ) -> String {
        // Only disk filenames need a digest. Memory and in-flight lookups use the same identity.
        let sizeKey = targetPixelSize.map { "px:\($0)" } ?? "original"
        return "\(sourceCacheKey(for: url, cacheIdentifier: cacheIdentifier))|\(sizeKey)"
    }

    private nonisolated func sourceCacheKey(for url: URL, cacheIdentifier: String?) -> String {
        if let cacheIdentifier, !cacheIdentifier.isEmpty {
            return "identifier:\(cacheIdentifier)"
        }
        return "url:\(url.absoluteString)"
    }

    private func diskCacheURL(forSourceKey sourceKey: String) -> URL {
        let digest = SHA256.hash(data: Data(sourceKey.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent("\(name).image")
    }

    private func storeInMemory(_ image: UIImage, forKey key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    private func hasFreshDiskEntry(at fileURL: URL) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path) else {
            return false
        }
        guard let modificationDate = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modificationDate) > maxCacheAge else {
            return true
        }
        do {
            try fileManager.removeItem(at: fileURL)
        } catch {
            imageCacheLogger.error(
                "Failed to remove stale cached image | path=\(fileURL.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
        }
        return false
    }

    private func downloadData(for url: URL) async -> Data? {
        do {
            let (data, response) = try await session.data(from: url)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                imageCacheLogger.error(
                    "Image request failed | url=\(url.absoluteString, privacy: .public) status=\(statusCode)"
                )
                return nil
            }
            return data
        } catch {
            imageCacheLogger.error(
                "Failed to download image | url=\(url.absoluteString, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    // MARK: - Decode queue work

    private static func readImage(at fileURL: URL, targetPixelSize: Int?) -> UIImage? {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            imageCacheLogger.error(
                "Failed to read cached image data | path=\(fileURL.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
        guard let image = decodedImage(from: data, targetPixelSize: targetPixelSize) else {
            // Evict the corrupt bytes before a download can replace them.
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return image
    }

    private static func write(_ data: Data, to fileURL: URL) {
        do {
            // Atomic so a crash or termination mid-write never leaves a truncated image behind.
            try data.write(to: fileURL, options: .atomic)
        } catch {
            imageCacheLogger.error(
                "Failed to write image cache data | path=\(fileURL.path, privacy: .public) bytes=\(data.count) error=\(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private static func decodedImage(from data: Data, targetPixelSize: Int?) -> UIImage? {
        let downsampled = targetPixelSize.flatMap { size in
            size > 0 ? downsampledImage(from: data, maxPixelSize: size) : nil
        }
        guard let image = downsampled ?? UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private static func downsampledImage(from data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }

        let downsampleOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private func scheduleDiskCleanupIfNeeded(reason: String, force: Bool = false) {
        let now = Date()
        if !force,
           let lastDiskCleanupDate,
           now.timeIntervalSince(lastDiskCleanupDate) < diskCleanupInterval {
            return
        }
        guard diskCleanupTask == nil else {
            return
        }

        diskCleanupTask = Task {
            await self.cleanupDiskCache(reason: reason)
        }
    }

    private func cleanupDiskCache(reason: String) async {
        defer {
            lastDiskCleanupDate = Date()
            diskCleanupTask = nil
        }

        let fileURLs: [URL]
        do {
            fileURLs = try fileManager.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            )
        } catch {
            imageCacheLogger.error(
                "Failed to enumerate image cache directory | reason=\(reason, privacy: .public) path=\(self.cacheDirectory.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
            return
        }
        
        var totalSize: Int64 = 0
        var filesToDelete: [URL] = []
        
        // Collect files and their info
        var fileInfos: [(url: URL, date: Date, size: Int64)] = []
        
        for fileURL in fileURLs {
            guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
                  let modificationDate = attributes[.modificationDate] as? Date,
                  let fileSize = attributes[.size] as? Int64 else {
                continue
            }
            
            // Remove files older than max age
            if Date().timeIntervalSince(modificationDate) > maxCacheAge {
                filesToDelete.append(fileURL)
                continue
            }
            
            fileInfos.append((fileURL, modificationDate, fileSize))
            totalSize += fileSize
        }
        
        // If over size limit, remove oldest files until under limit
        if totalSize > maxDiskCacheSize {
            // Sort by date (oldest first)
            fileInfos.sort { $0.date < $1.date }
            
            var sizeToFree = totalSize - maxDiskCacheSize
            for fileInfo in fileInfos {
                if sizeToFree <= 0 { break }
                filesToDelete.append(fileInfo.url)
                sizeToFree -= fileInfo.size
            }
        }
        
        // Delete files
        for fileURL in filesToDelete {
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                imageCacheLogger.error(
                    "Failed to remove cached image during cleanup | reason=\(reason, privacy: .public) path=\(fileURL.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
                )
            }
        }

        if !filesToDelete.isEmpty {
            imageCacheLogger.info(
                "Image cache cleanup completed | reason=\(reason, privacy: .public) removed=\(filesToDelete.count) scanned=\(fileURLs.count)"
            )
        }
    }
}
