import Foundation

struct ProcessMetrics {
    let uptime: TimeInterval
    let cpuTime: TimeInterval
    let physicalMB: Double?

    static func sample() -> Self {
        var usage = rusage()
        _ = getrusage(RUSAGE_SELF, &usage)
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        let micros = Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Self(uptime: ProcessInfo.processInfo.systemUptime, cpuTime: seconds + micros * 1e-6,
                    physicalMB: result == KERN_SUCCESS ? Double(vm.phys_footprint) / 1_048_576 : nil)
    }

    func cpuPercent(since old: Self?) -> Double? {
        guard let old, uptime - old.uptime > 0.1, cpuTime >= old.cpuTime else { return nil }
        return 100 * (cpuTime - old.cpuTime) / (uptime - old.uptime)
    }
}
