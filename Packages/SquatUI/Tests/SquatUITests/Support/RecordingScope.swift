import Foundation
@testable import SquatUI

/// Counts security-scope calls. `grants` is what `startAccessing` returns.
final class RecordingScope: SecurityScopeAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var _starts: [URL] = []
    private var _stops: [URL] = []
    private let grants: Bool
    init(grants: Bool = true) { self.grants = grants }

    var starts: [URL] { lock.withLock { _starts } }
    var stops: [URL] { lock.withLock { _stops } }

    func startAccessing(_ url: URL) -> Bool { lock.withLock { _starts.append(url) }; return grants }
    func stopAccessing(_ url: URL) { lock.withLock { _stops.append(url) } }
}
