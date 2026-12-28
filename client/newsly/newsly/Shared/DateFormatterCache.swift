import Foundation

/// Reuses configured `DateFormatter`s, which cost far more to create than to use.
/// Callers must not change a returned formatter.
final class DateFormatterCache {
    enum Format: Hashable {
        case fixed(String)
        case localizedTemplate(String)
    }

    private struct Key: Hashable {
        let format: Format
        let localeIdentifier: String
        let timeZone: TimeZone
    }

    static let shared = DateFormatterCache()

    private let lock = NSLock()
    private var formatters: [Key: DateFormatter] = [:]

    init(notificationCenter: NotificationCenter = .default) {
        // Region settings such as the 12/24-hour switch can change without changing the
        // locale identifier.
        notificationCenter.addObserver(
            self,
            selector: #selector(removeAll),
            name: NSLocale.currentLocaleDidChangeNotification,
            object: nil
        )
    }

    func formatter(_ format: Format, locale: Locale, timeZone: TimeZone) -> DateFormatter {
        let key = Key(format: format, localeIdentifier: locale.identifier, timeZone: timeZone)
        return lock.withLock {
            if let formatter = formatters[key] { return formatter }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            switch format {
            case .fixed(let pattern): formatter.dateFormat = pattern
            case .localizedTemplate(let template):
                formatter.setLocalizedDateFormatFromTemplate(template)
            }
            formatters[key] = formatter
            return formatter
        }
    }

    @objc private func removeAll() {
        lock.withLock { formatters.removeAll() }
    }
}
