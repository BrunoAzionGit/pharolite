import AppKit

/// Um app com todos os processos auxiliares somados (o Chrome vira uma linha, não quarenta).
struct AppGroup: Identifiable {
    let id: String              // caminho do .app ou do executável
    var name: String
    var pids: [pid_t] = []
    var cpu = 0.0               // 100 = um núcleo
    var mem = 0.0
    var disk = 0.0, net = 0.0   // bytes/s
    var files = 0
    var mine = true             // todos os processos são do usuário atual

    var isApp: Bool { id.hasSuffix(".app") }
    var isSystem: Bool {
        ["/System/Library/", "/usr/", "/sbin/", "/bin/", "/Library/Apple/"].contains { id.hasPrefix($0) }
    }
    /// Só oferece encerrar o que é do usuário e não faz parte do macOS.
    var canQuit: Bool { mine && !isSystem && !pids.contains(getpid()) }

    func level(_ m: Metric, ram: Double) -> Level {
        switch m {
        case .cpu: return .of(cpu, warn: Limits.appCPU.warn, bad: Limits.appCPU.bad)
        case .memory: return .of(mem / ram, warn: Limits.appMem.warn, bad: Limits.appMem.bad)
        case .disk: return .of(disk, warn: Limits.appDisk.warn, bad: Limits.appDisk.bad)
        case .network: return .of(net, warn: Limits.appNet.warn, bad: Limits.appNet.bad)
        case .files: return .ok
        }
    }
    func worst(ram: Double) -> Level { Metric.allCases.map { level($0, ram: ram) }.max() ?? .ok }

    func value(_ m: Metric) -> Double {
        switch m {
        case .cpu: return cpu
        case .memory: return mem
        case .disk: return disk
        case .network: return net
        case .files: return Double(files)
        }
    }
}

enum Metric: CaseIterable { case cpu, memory, disk, network, files }

func run(_ path: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.environment = ["LC_ALL": "C"]
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func processPath(_ pid: pid_t) -> String? {
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
}

/// Consumo por processo. Só roda com o painel aberto.
final class ProcessSampler {
    private struct Raw { var cpu = 0.0, disk = 0.0, net: Double? }
    private var last: [pid_t: Raw] = [:]
    private var lastTime = 0.0, lastNetTime = 0.0
    private var smooth: [String: Double] = [:]
    private let uid = getuid()
    private let tick: Double = {
        var tb = mach_timebase_info(); mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()

    /// O macOS diz qual app é "responsável" por um processo. Serve para somar as abas ao Safari e a máquina virtual ao Docker.
    private let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(s, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    /// Os processos da última leitura, um a um. Usado pela aba IA.
    private(set) var procs: [Proc] = []

    func sample(network: Bool, files: Bool = false) -> [AppGroup] {
        // O ps enxerga também os processos do sistema, sem pedir senha de administrador.
        let table = run("/bin/ps", ["-axo", "pid=,ppid=,uid=,time=,rss=,comm="])
        let net = network ? networkBytes() : [:]
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.1, now - lastTime), ndt = max(0.1, now - lastNetTime)
        var next: [pid_t: Raw] = [:], groups: [String: AppGroup] = [:], all: [Proc] = []

        for line in table.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count == 6, let pid = pid_t(f[0]), let ppid = pid_t(f[1]), let owner = uid_t(f[2]) else { continue }
            let path = processPath(pid) ?? String(f[5])
            if path == "/bin/ps" || path == "/usr/bin/nettop" { continue }

            var raw = Raw(cpu: Self.seconds(f[3])), mem = (Double(f[4]) ?? 0) * 1024
            if owner == uid, let r = usage(pid) {
                raw.cpu = Double(r.ri_user_time + r.ri_system_time) * tick
                raw.disk = Double(r.ri_diskio_bytesread + r.ri_diskio_byteswritten)
                mem = Double(r.ri_phys_footprint)
            }
            raw.net = network ? net[pid] : nil
            next[pid] = raw

            let key = groupKey(path, pid)
            var g = groups[key] ?? AppGroup(id: key, name: Self.name(key))
            g.pids.append(pid)
            g.mem += mem
            g.mine = g.mine && owner == uid
            if files, owner == uid { g.files += openFileCount(pid) }
            var proc = Proc(pid: pid, ppid: ppid, path: path, title: String(f[5]), cpu: 0, mem: mem)
            if let p = last[pid] {
                proc.cpu = max(0, raw.cpu - p.cpu) / dt * 100
                g.cpu += proc.cpu
                g.disk += max(0, raw.disk - p.disk) / dt
                if let a = raw.net, let b = p.net { g.net += max(0, a - b) / ndt }
            }
            groups[key] = g
            all.append(proc)
        }
        procs = all
        // Suaviza a CPU para a lista não ficar pulando de ordem.
        for (k, g) in groups {
            if let old = smooth[k] { groups[k]!.cpu = old * 0.5 + g.cpu * 0.5 }
        }
        smooth = last.isEmpty ? [:] : groups.mapValues(\.cpu)
        last = next
        lastTime = now
        if network { lastNetTime = now }
        return Array(groups.values)
    }

    private func usage(_ pid: pid_t) -> rusage_info_v4? {
        var r = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return rc == 0 ? r : nil
    }

    private func groupKey(_ path: String, _ pid: pid_t) -> String {
        if let app = Self.bundle(path) { return app }
        if path.hasPrefix("/System/"), path.contains(".xpc/"), let r = responsible?(pid), r > 0, r != pid,
           let rp = processPath(r) { return Self.bundle(rp) ?? rp }
        return path
    }

    /// O .app mais externo do caminho.
    static func bundle(_ path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    private static func name(_ key: String) -> String {
        let n = (key as NSString).lastPathComponent
        if n == "claude.app" || n == "claude" || key.contains("/claude/versions/") { return "Claude Code" }
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    /// "[dias-][horas:]min:seg.cc"
    static func seconds(_ s: Substring) -> Double {
        let d = s.split(separator: "-")
        let days = d.count == 2 ? Double(d[0]) ?? 0 : 0
        return days * 86400 + (d.last ?? "").split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private func networkBytes() -> [pid_t: Double] {
        var out: [pid_t: Double] = [:]
        for line in run("/usr/bin/nettop", ["-P", "-x", "-L", "1", "-J", "bytes_in,bytes_out"]).split(separator: "\n") {
            var f = line.split(separator: ",", omittingEmptySubsequences: false)
            if f.last == "" { f.removeLast() }
            guard f.count >= 3, let o = Double(f[f.count - 1]), let i = Double(f[f.count - 2]),
                  let dot = f[f.count - 3].lastIndex(of: "."),
                  let pid = pid_t(f[f.count - 3][f[f.count - 3].index(after: dot)...]) else { continue }
            out[pid] = i + o
        }
        return out
    }
}

// MARK: Arquivos abertos

private func descriptors(_ pid: pid_t) -> [proc_fdinfo] {
    let stride = MemoryLayout<proc_fdinfo>.stride
    let need = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
    guard need > 0 else { return [] }
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: need / stride + 16)
    let got = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride)))
    return got > 0 ? Array(fds.prefix(got / stride)) : []
}

func openFileCount(_ pid: pid_t) -> Int {
    descriptors(pid).reduce(0) { $0 + ($1.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) ? 1 : 0) }
}

/// Caminhos abertos, com os documentos do usuário primeiro. Lê só o caminho, nunca o conteúdo.
func openFiles(_ pids: [pid_t]) -> [String] {
    var paths = Set<String>()
    for pid in pids {
        for fd in descriptors(pid) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var v = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &v, size) == size else { continue }
            let p = withUnsafeBytes(of: &v.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if !p.isEmpty, p != "/", !p.hasPrefix("/dev/") { paths.insert(p) }
        }
    }
    let home = NSHomeDirectory() + "/"
    func rank(_ p: String) -> Int {
        guard p.hasPrefix(home) else { return 3 }
        if p.contains(".app/") { return 2 }
        return p.hasPrefix(home + "Library/") || p.contains("/.") ? 1 : 0
    }
    return paths.sorted { (rank($0), $0) < (rank($1), $1) }
}

// MARK: Encerrar

/// Pede para sair com educação (`force: false`) ou encerra na hora. Devolve quantos processos receberam o pedido.
func quit(_ g: AppGroup, force: Bool) -> Int {
    guard g.canQuit else { return 0 }
    // Só um .app entende o pedido educado; um executável solto recebe o sinal direto.
    let apps = g.isApp ? NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == g.id } : []
    if !apps.isEmpty { return apps.filter { force ? $0.forceTerminate() : $0.terminate() }.count }
    // O número pode ter sido reaproveitado por outro processo: confere o caminho antes.
    return g.pids.filter { pid in
        guard let p = processPath(pid), p == g.id || ProcessSampler.bundle(p) == g.id else { return false }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }.count
}
