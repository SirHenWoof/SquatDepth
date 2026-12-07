import Foundation

/// "Keep videos in history" backed by UserDefaults (D3). Default off. Read at save time.
// TODO(engineer): implement (read/write `Self.key` in `defaults`; default false).
public final class UserDefaultsHistorySettings: HistorySettings, @unchecked Sendable {
    public static let key = "history.keepVideos"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var keepVideos: Bool {
        get { false } // TODO(engineer)
        set { _ = newValue } // TODO(engineer)
    }
}
