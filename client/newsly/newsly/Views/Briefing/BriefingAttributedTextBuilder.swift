import UIKit

/// Inline discussion badge rendered after a source link. The icon and count
/// share one link target so the visible badge is also the complete tap target.
struct BriefingDiscussionChip: Equatable {
    let sourceKey: String
    let commentCount: Int?
}

struct BriefingAttributedTextBuilder {
    private static let markdownSourceLinkRegex = try! NSRegularExpression(
        pattern: #"\[((?:[^\[\]]|\[[^\]]*\])+)\]\(((?:newsly|news)://briefing/(content|news)/(\d+))\)"#
    )

    static let passageLineSpacing: CGFloat = 4

    /// Base size and ink for passage body text, before Dynamic Type scaling.
    struct BodyStyle: Equatable {
        let size: CGFloat
        let color: UIColor

        static let passage = BodyStyle(size: 17, color: .appReaderBodyText)
    }

    /// Body font before Dynamic Type scaling; `BriefingPassageView` scales it.
    static func passageBodyFont(bold: Bool = false, size: CGFloat = BodyStyle.passage.size) -> UIFont {
        UIFont.appSerif(size: size, weight: bold ? .semibold : .regular)
    }

    struct Result {
        let attributedText: NSAttributedString
        let plainText: String
    }

    func build(
        paragraphs: [APIBriefingParagraph],
        discussionChips: [String: BriefingDiscussionChip] = [:],
        aggregatorMonograms: [String: String] = [:],
        bodyStyle: BodyStyle = .passage
    ) -> Result {
        let output = NSMutableAttributedString()
        let baseFont = Self.passageBodyFont(size: bodyStyle.size)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = Self.passageLineSpacing
        paragraphStyle.paragraphSpacing = 10
        var emittedChipSourceKeys = Set<String>()

        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            if paragraphIndex > 0 {
                output.append(NSAttributedString(string: "\n\n"))
            }
            let runs = paragraph.runs
            for (runIndex, run) in runs.enumerated() {
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: Self.passageBodyFont(bold: run.bold, size: bodyStyle.size),
                    .foregroundColor: bodyStyle.color,
                    .paragraphStyle: paragraphStyle
                ]
                if run.kind == .source_link, let sourceKey = run.sourceKey {
                    attributes[.link] = url(for: sourceKey)
                    attributes[.foregroundColor] = UIColor.appAccent
                }
                if run.kind == .text && run.bold {
                    attributes[.font] = baseFont.withWeight(.semibold)
                }
                let text = Self.sanitizedRunText(for: run, at: runIndex, in: runs)
                guard !text.isEmpty else { continue }
                if run.kind == .source_link {
                    if let sourceKey = run.sourceKey {
                        appendAggregatorBadge(
                            for: sourceKey,
                            monograms: aggregatorMonograms,
                            attributes: attributes,
                            to: output
                        )
                    }
                    output.append(NSAttributedString(string: text, attributes: attributes))
                } else {
                    appendText(
                        text,
                        attributes: attributes,
                        discussionChips: discussionChips,
                        aggregatorMonograms: aggregatorMonograms,
                        emittedChipSourceKeys: &emittedChipSourceKeys,
                        paragraphStyle: paragraphStyle,
                        to: output
                    )
                }

                if run.kind == .source_link,
                   let sourceKey = run.sourceKey,
                   let chip = discussionChips[sourceKey],
                   emittedChipSourceKeys.insert(sourceKey).inserted {
                    output.append(discussionChipText(for: chip, paragraphStyle: paragraphStyle))
                }
            }
        }

        return Result(attributedText: output, plainText: output.string)
    }

    /// Prefixes a news link with its aggregator monogram. The badge carries the
    /// link's attributes so it opens the same source and wraps with the title.
    private func appendAggregatorBadge(
        for sourceKey: String,
        monograms: [String: String],
        attributes: [NSAttributedString.Key: Any],
        to output: NSMutableAttributedString
    ) {
        guard let monogram = monograms[sourceKey],
              let font = attributes[.font] as? UIFont
        else { return }
        let attachment = BriefingAggregatorBadge.attachment(monogram: monogram, alignedTo: font)
        let badge = NSMutableAttributedString(attachment: attachment)
        badge.addAttributes(attributes, range: NSRange(location: 0, length: badge.length))
        // Narrow no-break space separates the badge without letting it orphan.
        badge.append(NSAttributedString(string: "\u{202F}", attributes: attributes))
        output.append(badge)
    }

    private func discussionChipText(
        for chip: BriefingDiscussionChip,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let chipFont = UIFont.appSans(size: 12, weight: .semibold)
        let output = NSMutableAttributedString()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: chipFont,
            .foregroundColor: UIColor.appAccent,
            .paragraphStyle: paragraphStyle
        ]

        // Non-breaking space keeps the chip glued to the link it annotates.
        output.append(NSAttributedString(string: "\u{00A0}", attributes: [
            .font: chipFont,
            .paragraphStyle: paragraphStyle
        ]))
        let badgeStart = output.length

        let count = chip.commentCount.flatMap { $0 > 0 ? $0 : nil }

        let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        if let icon = UIImage(systemName: "bubble.left.and.bubble.right.fill", withConfiguration: symbolConfiguration)?
            .withTintColor(.appAccent, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment(image: icon)
            attachment.bounds = CGRect(
                x: 0,
                y: (chipFont.capHeight - icon.size.height) / 2,
                width: icon.size.width,
                height: icon.size.height
            )
            output.append(NSAttributedString(attachment: attachment))
            output.addAttributes(
                attributes,
                range: NSRange(location: output.length - 1, length: 1)
            )
        }

        if let count {
            // Narrow no-break space keeps the icon and count together.
            output.append(NSAttributedString(
                string: "\u{202F}\(Self.compactCount(count))",
                attributes: attributes
            ))
        }
        if output.length > badgeStart,
           let discussionURL = discussionURL(for: chip.sourceKey) {
            output.addAttribute(
                .link,
                value: discussionURL,
                range: NSRange(location: badgeStart, length: output.length - badgeStart)
            )
        }
        return output
    }

    private func appendText(
        _ text: String,
        attributes: [NSAttributedString.Key: Any],
        discussionChips: [String: BriefingDiscussionChip],
        aggregatorMonograms: [String: String],
        emittedChipSourceKeys: inout Set<String>,
        paragraphStyle: NSParagraphStyle,
        to output: NSMutableAttributedString
    ) {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = Self.markdownSourceLinkRegex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else {
            output.append(NSAttributedString(string: text, attributes: attributes))
            return
        }

        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output.append(NSAttributedString(
                    string: nsText.substring(with: NSRange(
                        location: cursor,
                        length: match.range.location - cursor
                    )),
                    attributes: attributes
                ))
            }

            if let sourceKey = Self.sourceKey(from: match, in: nsText),
               let url = url(for: sourceKey) {
                var linkAttributes = attributes
                linkAttributes[.link] = url
                linkAttributes[.foregroundColor] = UIColor.appAccent
                appendAggregatorBadge(
                    for: sourceKey,
                    monograms: aggregatorMonograms,
                    attributes: linkAttributes,
                    to: output
                )
                output.append(NSAttributedString(
                    string: nsText.substring(with: match.range(at: 1)),
                    attributes: linkAttributes
                ))
                if let chip = discussionChips[sourceKey],
                   emittedChipSourceKeys.insert(sourceKey).inserted {
                    output.append(discussionChipText(for: chip, paragraphStyle: paragraphStyle))
                }
            } else {
                output.append(NSAttributedString(
                    string: nsText.substring(with: match.range),
                    attributes: attributes
                ))
            }
            cursor = NSMaxRange(match.range)
        }

        if cursor < nsText.length {
            output.append(NSAttributedString(
                string: nsText.substring(with: NSRange(
                    location: cursor,
                    length: nsText.length - cursor
                )),
                attributes: attributes
            ))
        }
    }

    static func sourceKeys(in text: String) -> [String] {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        return markdownSourceLinkRegex
            .matches(in: text, range: fullRange)
            .compactMap { sourceKey(from: $0, in: nsText) }
    }

    private static func sourceKey(from match: NSTextCheckingResult, in text: NSString) -> String? {
        guard match.numberOfRanges >= 5 else { return nil }
        let kind = text.substring(with: match.range(at: 3))
        let id = text.substring(with: match.range(at: 4))
        return "\(kind):\(id)"
    }

    /// Older stored briefings can carry leftover `**` markers where the
    /// composer bolded a source link (`**[title](url)**`); the parser split at
    /// the link and leaked the markers as literal text. Strip them only when
    /// they touch a source link so genuine asterisks in prose survive.
    static func sanitizedRunText(
        for run: APIBriefingRun,
        at index: Int,
        in runs: [APIBriefingRun]
    ) -> String {
        guard run.kind == .text else { return run.text }
        var text = run.text
        let previousIsLink = index > 0 && runs[index - 1].kind == .source_link
        let nextIsLink = index + 1 < runs.count && runs[index + 1].kind == .source_link
        if previousIsLink, text.hasPrefix("**") {
            text = String(text.dropFirst(2))
        }
        if nextIsLink, text.hasSuffix("**") {
            text = String(text.dropLast(2))
        }
        return text
    }

    static func compactCount(_ count: Int) -> String {
        guard count >= 1000 else { return "\(count)" }
        let thousands = Double(count) / 1000
        let rounded = (thousands * 10).rounded() / 10
        if rounded >= 10 || rounded == rounded.rounded() {
            return "\(Int(rounded.rounded()))k"
        }
        return String(format: "%.1fk", rounded)
    }

    private func url(for sourceKey: String) -> URL? {
        let parts = sourceKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return URL(string: "newsly://briefing/\(parts[0])/\(parts[1])")
    }

    private func discussionURL(for sourceKey: String) -> URL? {
        let parts = sourceKey.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return URL(string: "newsly://briefing/discussion/\(parts[0])/\(parts[1])")
    }

}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight.rawValue]
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
