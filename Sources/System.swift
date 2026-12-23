import Foundation
import IOKit

/// Estado mostrado na barra e nas linhas.
enum Level: Int, Comparable {
    case ok, warn, bad
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    static func of(_ v: Double, warn: Double, bad: Double) -> Level {
        v >= bad ? .bad : v >= warn ? .warn : .ok
    }
}

/// Limites num lugar só, para ajustar fácil.
enum Limits {
    static let cpuTotal = (warn: 0.60, bad: 0.85)          // fração da máquina, média de ~15 s
    static let diskFree = (warn: 0.10, bad: 0.05)          // fração livre
    static let appCPU = (warn: 40.0, bad: 100.0)           // 100 = um núcleo inteiro
    static let appMem = (warn: 0.10, bad: 0.25)            // fração da RAM
    static let appDisk = (warn: 10e6, bad: 50e6)           // bytes/s
    static let appNet = (warn: 2e6, bad: 10e6)             // bytes/s
    static let browserAgeDays = (warn: 60, bad: 120)       // dias desde a assinatura do fabricante
    static let browserIdleDays = 90                        // dias sem abrir
}

struct SystemStats {
    var cpu = 0.0                       // 0...1
    var memUsed = 0.0, memTotal = 1.0, swapUsed = 0.0
    var pressure = Level.ok             // pressão de memória calculada pelo próprio macOS
    var diskFree = 0.0, diskTotal = 1.0
    var diskRead = 0.0, diskWrite = 0.0 // bytes/s
    var netIn = 0.0, netOut = 0.0       // bytes/s

    var cpuLevel: Level { .of(cpu, warn: Limits.cpuTotal.warn, bad: Limits.cpuTotal.bad) }
    var diskLevel: Level {
        let f = diskFree / diskTotal
        return f < Limits.diskFree.bad ? .bad : f < Limits.diskFree.warn ? .warn : .ok
    }
    var level: Level { max(cpuLevel, pressure, diskLevel) }
}

func sysctlValue<T: BitwiseCopyable>(_ name: String, _ initial: T) -> T {
    var v = initial
    var size = MemoryLayout<T>.size
    sysctlbyname(name, &v, &size, nil, 0)
    return v
}

/// Totais da máquina. Só chamadas de kernel, sem abrir processo nenhum.
final class SystemSampler {
    private static let host = mach_host_self()
    private static let memTotal = Double(sysctlValue("hw.memsize", UInt64(0)))
    private var ticks: (busy: UInt64, total: UInt64)?
    private var cpuHistory: [Double] = []
    private let window: Int
    private var io: (t: Double, r: UInt64, w: UInt64, i: UInt64, o: UInt64)?

    /// `window`: quantas leituras de CPU entram na média, para um pico curto não mudar a cor.
    init(window: Int) { self.window = window }

    func sample(rates: Bool) -> SystemStats {
        var s = SystemStats()
        s.cpu = cpu()
        memory(&s)
        var fs = statfs()
        if statfs("/System/Volumes/Data", &fs) == 0 || statfs("/", &fs) == 0 {
            s.diskTotal = max(1, Double(fs.f_blocks) * Double(fs.f_bsize))
            s.diskFree = Double(fs.f_bavail) * Double(fs.f_bsize)
        }
        if rates { ioRates(&s) }
        return s
    }

    private func cpu() -> Double {
        var info = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                host_statistics(Self.host, HOST_CPU_LOAD_INFO, $0, &n)
            }
        }
        guard ok == KERN_SUCCESS else { return 0 }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3), total = busy + UInt64(t.2)
        if let p = ticks, total > p.total, busy >= p.busy {
            cpuHistory.append(Double(busy - p.busy) / Double(total - p.total))
            if cpuHistory.count > window { cpuHistory.removeFirst() }
        }
        ticks = (busy, total)
        return cpuHistory.isEmpty ? 0 : cpuHistory.reduce(0, +) / Double(cpuHistory.count)
    }

    private func memory(_ s: inout SystemStats) {
        s.memTotal = Self.memTotal
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                host_statistics64(Self.host, HOST_VM_INFO64, $0, &n)
            }
        }
        if ok == KERN_SUCCESS {
            // Mesma conta do Monitor de Atividade: apps + wired + comprimida
            let app = Double(vm.internal_page_count) - Double(vm.purgeable_count)
            s.memUsed = (app + Double(vm.wire_count) + Double(vm.compressor_page_count)) * Double(getpagesize())
        }
        s.swapUsed = Double(sysctlValue("vm.swapusage", xsw_usage()).xsu_used)
        let p = sysctlValue("kern.memorystatus_vm_pressure_level", Int32(1))
        s.pressure = p >= 4 ? .bad : p >= 2 ? .warn : .ok
    }

    private func ioRates(_ s: inout SystemStats) {
        let now = ProcessInfo.processInfo.systemUptime
        let d = Self.diskBytes(), n = Self.netBytes()
        if let p = io, now > p.t {
            let dt = now - p.t
            func rate(_ a: UInt64, _ b: UInt64) -> Double { a > b ? Double(a - b) / dt : 0 }
            s.diskRead = rate(d.0, p.r); s.diskWrite = rate(d.1, p.w)
            s.netIn = rate(n.0, p.i); s.netOut = rate(n.1, p.o)
        }
        io = (now, d.0, d.1, n.0, n.1)
    }

    private static func diskBytes() -> (UInt64, UInt64) {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &it) == KERN_SUCCESS
        else { return (0, 0) }
        defer { IOObjectRelease(it) }
        var r: UInt64 = 0, w: UInt64 = 0
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            if let st = IORegistryEntryCreateCFProperty(e, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                r += (st["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                w += (st["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
        }
        return (r, w)
    }

    /// Soma as interfaces físicas (en*). VPN (utun) fica fora para não contar o mesmo byte duas vezes.
    private static func netBytes() -> (UInt64, UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return (0, 0) }
        var i: UInt64 = 0, o: UInt64 = 0, off = 0
        buf.withUnsafeBytes { raw in
            while off + MemoryLayout<if_msghdr>.size <= len {
                let h = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, off + MemoryLayout<if_msghdr2>.size <= len {
                    let m = raw.loadUnaligned(fromByteOffset: off, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        i += m.ifm_data.ifi_ibytes; o += m.ifm_data.ifi_obytes
                    }
                }
                off += Int(h.ifm_msglen)
            }
        }
        return (i, o)
    }
}
