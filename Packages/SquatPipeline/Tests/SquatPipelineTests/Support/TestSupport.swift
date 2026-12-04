import Foundation
import Darwin

/// Thread-safe counter/log shared with @Sendable closures.
final class Recorder<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func append(_ e: Element) { lock.withLock { items.append(e) } }
    var all: [Element] { lock.withLock { items } }
    var count: Int { lock.withLock { items.count } }
}

/// Collects an AsyncStream; returns nil if the stream does not finish within `timeout` seconds.
func collect(_ stream: AsyncStream<Double>, timeout: Double = 10) async -> [Double]? {
    await withTaskGroup(of: [Double]?.self) { group in
        group.addTask {
            var values: [Double] = []
            for await v in stream { values.append(v) }
            return values
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(timeout))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// Resident footprint of this process in bytes (phys_footprint).
func currentFootprintBytes() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return kr == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

/// Repo-relative locations (tests run from the package dir; derive the repo root from this file).
enum FixturePaths {
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // -> .../Support
        .deletingLastPathComponent()  // -> .../SquatPipelineTests
        .deletingLastPathComponent()  // -> .../Tests
        .deletingLastPathComponent()  // -> .../SquatPipeline
        .deletingLastPathComponent()  // -> .../Packages
        .deletingLastPathComponent()  // -> repo root
    static var fixtures: URL { repoRoot.appendingPathComponent("Fixtures") }
    static var videos: URL { fixtures.appendingPathComponent("videos") }
    static var labels: URL { fixtures.appendingPathComponent("labels") }
    static var manifest: URL { fixtures.appendingPathComponent("manifest.json") }

    /// First video present in Fixtures/videos, if any.
    static var firstVideo: URL? {
        let exts: Set<String> = ["mov", "mp4", "m4v", "hevc"]
        let files = (try? FileManager.default.contentsOfDirectory(at: videos, includingPropertiesForKeys: nil)) ?? []
        return files.filter { exts.contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }.first
    }
}
