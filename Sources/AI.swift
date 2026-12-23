import Foundation

/// Um processo já medido, com quem o abriu.
struct Proc { let pid, ppid: pid_t; let path: String, title: String; var cpu, mem: Double }

/// Uma sessão do Claude Code com tudo que ela abriu: servidores MCP, terminais, builds.
struct AISession: Identifiable {
    let id: pid_t
    var name: String, folder: String
    var busy: Bool?                 // nil = o Claude Code não informou
    var started: Date?
    var cpu = 0.0, own = 0.0, childrenMem = 0.0
    var children: [String] = []     // "node ×4"
    var mem: Double { own + childrenMem }
}

struct AIUsage {
    var desktop: (cpu: Double, mem: Double, count: Int)?
    var sessions: [AISession] = []
    var others: [AppGroup] = []
    var claudeMem: Double { (desktop?.mem ?? 0) + sessions.reduce(0) { $0 + $1.mem } }
}

enum AI {
    /// Outros apps de IA, pelo nome do app ou do executável.
    private static let known: Set<String> = [
        "chatgpt", "chatgpt atlas", "codex", "ollama", "lm studio", "cursor", "windsurf", "gemini", "copilot",
        "perplexity", "comet", "jan", "msty", "llama-server", "opencode", "goose",
    ]

    static func isClaudeCode(_ p: Proc) -> Bool {
        p.path.hasSuffix("/claude.app/Contents/MacOS/claude") || p.path.contains("/claude/versions/")
            || (p.path as NSString).lastPathComponent == "claude" || (p.title as NSString).lastPathComponent == "claude"
    }

    static func usage(_ procs: [Proc], _ groups: [AppGroup]) -> AIUsage {
        var out = AIUsage()
        let kids = Dictionary(grouping: procs.filter { $0.pid != $0.ppid }, by: \.ppid)
        let code = procs.filter(isClaudeCode)
        let codePids = Set(code.map(\.pid))
        let parent = Dictionary(procs.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { a, _ in a })
        func insideSession(_ p: Proc) -> Bool {
            var q = p.ppid, hops = 0
            while q > 1, hops < 64 { if codePids.contains(q) { return true }; q = parent[q] ?? 0; hops += 1 }
            return false
        }
        // Um claude aberto por outro claude conta dentro da sessão de quem o abriu.
        for c in code where !insideSession(c) {
            var s = describe(c), stack = kids[c.pid] ?? [], seen = Set([c.pid]), names: [String: Int] = [:]
            s.cpu = c.cpu; s.own = c.mem
            while let k = stack.popLast() {
                guard seen.insert(k.pid).inserted else { continue }
                s.cpu += k.cpu; s.childrenMem += k.mem
                names[isClaudeCode(k) ? "claude" : (k.path as NSString).lastPathComponent, default: 0] += 1
                stack += kids[k.pid] ?? []
            }
            s.children = names.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { $0.value > 1 ? "\($0.key) ×\($0.value)" : $0.key }
            out.sessions.append(s)
        }
        out.sessions.sort { $0.mem > $1.mem }
        if let d = groups.first(where: { $0.id.hasSuffix("/Claude.app") }) { out.desktop = (d.cpu, d.mem, d.pids.count) }
        out.others = groups.filter { known.contains($0.name.lowercased()) }.sorted { $0.mem > $1.mem }
        return out
    }

    /// Nome e estado vêm do registro que o próprio Claude Code mantém. O formato não é documentado,
    /// então tudo é opcional: sem ele, a pasta de trabalho identifica a sessão.
    private static func describe(_ p: Proc) -> AISession {
        struct Record: Decodable { var name: String?, cwd: String?, status: String?, startedAt: Double? }
        let file = NSHomeDirectory() + "/.claude/sessions/\(p.pid).json"
        let r = FileManager.default.contents(atPath: file).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
        let folder = r?.cwd ?? workingFolder(p.pid) ?? ""
        let base = (folder as NSString).lastPathComponent
        return AISession(id: p.pid, name: r?.name ?? (base.isEmpty ? "Sessão \(p.pid)" : base), folder: folder,
                         busy: r?.status.map { $0 != "idle" }, started: r?.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) })
    }

    private static func workingFolder(_ pid: pid_t) -> String? {
        var v = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, size) == size else { return nil }
        let s = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return s.isEmpty ? nil : s
    }
}
