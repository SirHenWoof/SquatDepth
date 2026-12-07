import Foundation

/// "Keep videos in history" backed by UserDefaults (D3). Default off (an absent key reads false). Read at save time,
/// so turning it on or off affects only sets saved afterwards.
public final class UserDefaultsHistorySettings: HistorySettings, @unchecked Sendable {
    // @unchecked: UserDefaults is documented thread-safe and this class holds no other state.
    public static let key = "history.keepVideos"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var keepVideos: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}
