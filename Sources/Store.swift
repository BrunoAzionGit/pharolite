import SwiftUI

enum Tab: String, CaseIterable {
    case heavy = "Resumo", cpu = "CPU", memory = "Memória", disk = "Disco", network = "Rede",
         files = "Arquivos", browsers = "Navegadores", ai = "IA"
    var metric: Metric? {
        switch self {
        case .cpu: return .cpu
        case .memory: return .memory
        case .disk: return .disk
        case .network: return .network
        case .files: return .files
        default: return nil
        }
    }
}

struct Finding: Identifiable {
    let id: String
    let level: Level
    let title: String, text: String
    let group: AppGroup?
    let tab: Tab?
}

/// Dados do painel. Existe só enquanto o painel está aberto; fechou, para tudo.
final class Store: ObservableObject {
    @Published var stats = SystemStats()
    @Published var groups: [AppGroup] = []
    @Published var browsers: [Browser] = []
    @Published var ai: AIUsage?
    @Published var ready = false
    @Published var netReady = false
    @Published var tab = Tab.heavy { didSet { selected = nil; if tab == .network { netReady = false }; refresh() } }
    @Published var selected: String? { didSet { files = nil; confirm = nil; message = nil; if selected != nil { loadFiles() } } }
    @Published var files: [String]?
    @Published var confirm: Bool?            // nil = nada; false = encerrar; true = forçar
    @Published var message: String?
    @Published var checking = false
    @Published var checkNote: String?
    @Published var selfUse = (cpu: 0.0, mem: 0.0)

    private let queue = DispatchQueue(label: "pharolite.painel", qos: .userInitiated)
    private let system = SystemSampler(window: 2)
    private let procs = ProcessSampler()
    private var timer: DispatchSourceTimer?
    private var samples = 0, netSamples = 0     // usados só na fila
    private var busy = false

    func start() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 2.5, leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in self?.refresh() }
        t.resume()
        timer = t
        refresh()
        queue.async { [weak self] in
            let b = Browsers.installed()
            DispatchQueue.main.async { self?.browsers = b }
        }
    }
    func stop() { timer?.cancel(); timer = nil }

    func refresh() {
        guard !busy else { return }
        busy = true
        let net = tab == .network, wantAI = tab == .ai, wantFiles = tab == .files
        queue.async { [weak self] in
            guard let self else { return }
            let s = self.system.sample(rates: true)
            let g = self.procs.sample(network: net, files: wantFiles)
            let ai = wantAI ? AI.usage(self.procs.procs, g) : nil
            self.samples += 1
            self.netSamples = net ? self.netSamples + 1 : 0
            let ready = self.samples > 1, netReady = self.netSamples > 1
            DispatchQueue.main.async {
                self.busy = false
                self.stats = s
                self.groups = g
                self.ready = ready
                self.ai = ai
                self.netReady = netReady && self.tab == .network
                if let me = g.first(where: { $0.pids.contains(getpid()) }) { self.selfUse = (me.cpu, me.mem) }
                if let id = self.selected, !g.contains(where: { $0.id == id }) { self.selected = nil }
            }
        }
    }

    func top(_ m: Metric) -> [AppGroup] {
        groups.filter { $0.value(m) > 0 }.sorted { $0.value(m) > $1.value(m) }.prefix(25).map { $0 }
    }

    func usage(of b: Browser) -> AppGroup? { groups.first { $0.id == b.id } }

    var findings: [Finding] {
        var out: [Finding] = []
        let s = stats
        if s.pressure != .ok {
            out.append(Finding(id: "mem", level: s.pressure, title: "Falta memória",
                text: "O macOS está comprimindo memória ou usando o disco (\(bytes(s.swapUsed)) em swap). Feche o que mais ocupa.",
                group: nil, tab: .memory))
        }
        if s.diskLevel != .ok {
            out.append(Finding(id: "disk", level: s.diskLevel, title: "Disco quase cheio",
                text: "Restam \(bytes(s.diskFree)) de \(bytes(s.diskTotal)).", group: nil, tab: nil))
        }
        for g in groups {
            let l = g.worst(ram: s.memTotal)
            guard l != .ok else { continue }
            var why: [String] = []
            if g.level(.cpu, ram: s.memTotal) != .ok { why.append("CPU em \(percent(g.cpu)) de um núcleo") }
            if g.level(.memory, ram: s.memTotal) != .ok {
                why.append("\(bytes(g.mem)) de memória, \(percent(g.mem / s.memTotal * 100)) do total")
            }
            if g.level(.disk, ram: s.memTotal) != .ok { why.append("disco a \(bytes(g.disk))/s") }
            if g.level(.network, ram: s.memTotal) != .ok { why.append("rede a \(bytes(g.net))/s") }
            out.append(Finding(id: g.id, level: l, title: g.name, text: why.joined(separator: " · "), group: g, tab: nil))
        }
        for b in browsers where b.status.0 != .ok || b.idle != nil {
            let text = [b.status.0 == .ok ? nil : b.status.1, b.idle].compactMap { $0 }.joined(separator: " · ")
            out.append(Finding(id: "browser:" + b.id, level: max(.warn, b.status.0), title: b.name + " " + b.version,
                               text: text, group: nil, tab: .browsers))
        }
        // Primeiro o estado da máquina, depois os culpados.
        func rank(_ f: Finding) -> (Int, Int, Double) {
            (f.group == nil && f.tab != .browsers ? 1 : 0, f.level.rawValue, f.group?.mem ?? 0)
        }
        return out.sorted { rank($0) > rank($1) }
    }

    private func loadFiles() {
        guard let g = groups.first(where: { $0.id == selected }) else { return }
        queue.async { [weak self] in
            let f = openFiles(g.pids)
            DispatchQueue.main.async { if self?.selected == g.id { self?.files = f } }
        }
    }

    func doQuit(_ g: AppGroup, force: Bool) {
        confirm = nil
        let n = quit(g, force: force)
        message = n == 0 ? "O macOS não deixou encerrar." : force ? "Encerrado à força."
            : "Pedido enviado. Se houver algo não salvo, o app pergunta antes de fechar."
    }

    func checkOnline() {
        checking = true
        checkNote = nil
        Browsers.latestVersions { [weak self] v in
            guard let self else { return }
            self.checking = false
            self.checkNote = v.count == 2 ? nil : v.isEmpty ? "Sem resposta do Google e da Mozilla." : "Só um dos dois fabricantes respondeu."
            for i in self.browsers.indices { self.browsers[i].latest = v[self.browsers[i].bundleID] ?? self.browsers[i].latest }
        }
    }
}

private let br = Locale(identifier: "pt_BR")
func bytes(_ v: Double) -> String {
    let u = ["B", "KB", "MB", "GB", "TB"]
    var x = max(0, v), i = 0
    while x >= 1000, i < 4 { x /= 1024; i += 1 }
    return String(format: x < 10 && i > 1 ? "%.1f" : "%.0f", locale: br, x) + " " + u[i]
}
func percent(_ v: Double) -> String { String(format: v < 10 ? "%.1f" : "%.0f", locale: br, v) + "%" }
