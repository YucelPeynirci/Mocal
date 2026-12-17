import Foundation
import Darwin

/// Live memory signals. Raw free memory is misleading on macOS, so the panel
/// reports the kernel's pressure level, reclaimable headroom and swap use.
struct Headroom: Equatable {
    enum Pressure: Int { case normal = 1, warning = 2, critical = 4 }
    var pressure: Pressure
    var availableBytes: UInt64   // free + inactive + purgeable
    var swapUsedBytes: UInt64

    static func sample() -> Headroom {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = UInt64(vm_kernel_page_size)
        // Darwin's free_count already includes speculative pages.
        let pages = kr == KERN_SUCCESS
            ? UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
            : 0

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        return Headroom(pressure: Pressure(rawValue: Int(level)) ?? .normal,
                        availableBytes: pages * page,
                        swapUsedBytes: UInt64(swap.xsu_used))
    }
}
