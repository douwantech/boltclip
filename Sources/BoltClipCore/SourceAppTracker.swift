import Foundation

public struct AppIdentity: Equatable, Hashable, Sendable {
    public var bundleID: String?
    public var name: String?
    public var path: String?

    public init(bundleID: String?, name: String?, path: String?) {
        self.bundleID = bundleID
        self.name = name
        self.path = path
    }
}

/// Decides which app a copy came from. The clipboard is polled, so a copy can be noticed a moment after the user
/// pressed ⌘C and switched apps; a change seen within 1 s of an app switch is credited to the previous app.
public struct SourceAppTracker: Sendable {
    public static let switchGrace: TimeInterval = 1.0

    public private(set) var current: AppIdentity?
    public private(set) var previous: AppIdentity?
    public private(set) var lastSwitch: Date?

    public init() {}

    /// Pass nil when BoltClip itself became frontmost.
    public mutating func didActivate(_ app: AppIdentity?, at date: Date) {
        guard app?.bundleID != current?.bundleID else { return }
        previous = current
        current = app
        lastSwitch = date
    }

    /// `frontmost` is the frontmost app at detection time, or nil if that is BoltClip itself.
    public func source(at date: Date, frontmost: AppIdentity?) -> AppIdentity? {
        if let lastSwitch, date.timeIntervalSince(lastSwitch) < Self.switchGrace {
            return previous ?? frontmost
        }
        return frontmost
    }
}

/// "Copied today 13:31", "Copied yesterday 09:05", "Copied Aug 7 09:05", "Copied Aug 7, 2025 09:05".
public enum CopiedTimeFormatter {
    public static func string(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = formatter("HH:mm", calendar: calendar).string(from: date)
        if calendar.isDate(date, inSameDayAs: now) {
            return "Copied today \(time)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Copied yesterday \(time)"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return "Copied \(formatter("MMM d", calendar: calendar).string(from: date)) \(time)"
        }
        return "Copied \(formatter("MMM d, yyyy", calendar: calendar).string(from: date)) \(time)"
    }

    private static func formatter(_ format: String, calendar: Calendar) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f
    }
}
