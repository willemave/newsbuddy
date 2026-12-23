import Foundation

/// Arranges an Articles or Podcasts lens into a varied contents page. Items keep
/// their feed order, so paging and scroll-past read tracking are unaffected; only
/// their size varies, and more interesting items get the larger slots.
///
/// The arrangement depends only on immutable content and stable source keys. Marking
/// an item read never resizes it, and the same list always lays out the same way.
/// Each band is chosen from the front of the list, so loading another page can
/// rearrange only the final band.
enum BriefingEditorialGridLayout {
    struct Item: Equatable {
        let sourceKey: String
        let kind: BriefingSourceCard.Kind
        let hasArtwork: Bool
        let lengthMinutes: Int?
        let summaryLength: Int
        let keyPointCount: Int
        /// The card writer's 1-5 rating. Unrated items count as an average 3, so
        /// a rating never favours newer cards merely for having one.
        var editorialInterest: Int?
    }

    enum Band: Equatable {
        /// Full width: image, title, and a two-line summary.
        case featuredWide(Int)
        /// Two equal columns.
        case splitPair(leading: Int, trailing: Int)
        /// Two columns where the more interesting item gets the wider one.
        case asymmetricPair(leading: Int, trailing: Int, wider: PairSide)
        /// A text-led row, with a thumbnail only when there is artwork.
        case compactFeatureRow(Int)

        /// Indices into the item list, in feed order.
        var indices: [Int] {
            switch self {
            case .featuredWide(let index), .compactFeatureRow(let index): [index]
            case .splitPair(let leading, let trailing), .asymmetricPair(let leading, let trailing, _):
                [leading, trailing]
            }
        }
    }

    enum PairSide: Equatable {
        case leading
        case trailing
    }

    /// Score gap at which a pair stops being equal.
    static let asymmetryThreshold = 1.2
    /// Artwork plus some depth or substance; below this an item is not a feature.
    private static let featureThreshold = 5.0
    /// A wide item recurs every three to five items: at least one pair separates two
    /// wide bands, and after two pairs the next one is due whatever its score.
    private static let minimumItemsBetweenWides = 2
    private static let maximumItemsBetweenWides = 4

    static func bands(for items: [Item], lensKey: String, singleColumn: Bool) -> [Band] {
        if singleColumn {
            return items.indices.map { items[$0].hasArtwork ? .featuredWide($0) : .compactFeatureRow($0) }
        }

        let scores = items.map { interestScore(for: $0, lensKey: lensKey) }
        var bands: [Band] = []
        var itemsSinceWide = minimumItemsBetweenWides
        var index = 0
        while index < items.count {
            let next = index + 1
            let canPair = next < items.count && items[index].hasArtwork && items[next].hasArtwork
            let band: Band
            if canPair {
                let isFeature = scores[index] >= featureThreshold && scores[index] >= scores[next]
                let isWideDue = itemsSinceWide >= maximumItemsBetweenWides
                if isWideDue || (isFeature && itemsSinceWide >= minimumItemsBetweenWides) {
                    band = .featuredWide(index)
                } else {
                    band = pair(index, next, scores: scores)
                }
            } else if items[index].hasArtwork, next < items.count, itemsSinceWide >= minimumItemsBetweenWides {
                // Its neighbour has no artwork to pair with.
                band = .featuredWide(index)
            } else {
                band = .compactFeatureRow(index)
            }

            if case .featuredWide = band {
                itemsSinceWide = 0
            } else {
                itemsSinceWide += band.indices.count
            }
            bands.append(band)
            index += band.indices.count
        }
        return bands
    }

    private static func pair(_ leading: Int, _ trailing: Int, scores: [Double]) -> Band {
        guard abs(scores[leading] - scores[trailing]) >= asymmetryThreshold else {
            return .splitPair(leading: leading, trailing: trailing)
        }
        return .asymmetricPair(
            leading: leading,
            trailing: trailing,
            wider: scores[leading] > scores[trailing] ? .leading : .trailing
        )
    }

    // MARK: Interest

    /// Artwork, depth, and substance, plus a small stable jitter so equal items
    /// do not settle into a visible pattern.
    static func interestScore(for item: Item, lensKey: String) -> Double {
        var score = item.hasArtwork ? 3.0 : 0
        score += depthScore(kind: item.kind, minutes: item.lengthMinutes ?? 0)
        if item.summaryLength >= 180 || item.keyPointCount >= 3 {
            score += 1.5
        } else if item.summaryLength >= 90 {
            score += 0.8
        }
        if let editorialInterest = item.editorialInterest {
            score += Double(min(max(editorialInterest, 1), 5) - 3) * 1.5
        }
        return score + jitter(for: "\(lensKey)|\(item.sourceKey)")
    }

    private static func depthScore(kind: BriefingSourceCard.Kind, minutes: Int) -> Double {
        switch (kind, minutes) {
        case (.article, 12...): 2.5
        case (.article, 8...): 1.5
        case (.article, 4...): 0.5
        case (.podcast, 60...): 2.2
        case (.podcast, 30...): 1.4
        case (.podcast, 15...): 0.6
        default: 0
        }
    }

    /// Uniform in -1.2...1.2. FNV-1a because `Hasher` is seeded per launch.
    private static func jitter(for key: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        // FNV-1a barely moves its high bits for a change in the last byte, and
        // source keys differ mostly there ("content:101", "content:102").
        hash ^= hash >> 32
        return Double(hash & 0xffff) / Double(0xffff) * 2.4 - 1.2
    }
}
