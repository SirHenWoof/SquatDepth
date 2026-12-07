import Darwin
import Foundation

/// Process-wide peak physical footprint (what Xcode's memory gauge and jetsam use), in MB.
/// Falls back to the peak resident set size when the task_vm_info ledger is unavailable.
enum PeakFootprint {
    static func megabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS, info.ledger_phys_footprint_peak > 0 {
            return Double(info.ledger_phys_footprint_peak) / 1_048_576
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576  // bytes on Darwin
    }
}
