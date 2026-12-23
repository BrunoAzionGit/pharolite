import SwiftUI

extension Level {
    var color: Color { self == .bad ? .red : self == .warn ? .yellow : .green }
    var word: String { self == .bad ? "Pesado" : self == .warn ? "Atenção" : "Tudo bem" }
    var symbol: String { self == .bad ? "exclamationmark.octagon.fill" : self == .warn ? "exclamationmark.triangle.fill" : "checkmark.circle.fill" }
}

struct Panel: View {
    @ObservedObject var store: Store
    @ObservedObject var bar: BarController
    static let size = CGSize(width: 480, height: 580)

    var body: some View {
        VStack(spacing: 0) {
            tiles.padding(12)
            Picker("", selection: $store.tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .padding(.horizontal, 12).padding(.bottom, 10)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: Topo

    private var tiles: some View {
        let s = store.stats
        return HStack(spacing: 8) {
            tile("CPU", store.ready ? percent(s.cpu * 100) : "–", "de \(ProcessInfo.processInfo.processorCount) núcleos", s.cpuLevel, .cpu)
            tile("Memória", percent(s.memUsed / s.memTotal * 100), "\(bytes(s.memUsed)) de \(bytes(s.memTotal))", s.pressure, .memory)
            tile("Disco", bytes(s.diskFree), "livres de \(bytes(s.diskTotal))", s.diskLevel, .disk)
            tile("Rede", store.ready ? bytes(s.netIn + s.netOut) + "/s" : "–", "↓ \(bytes(s.netIn))  ↑ \(bytes(s.netOut))", nil, .network)
        }
    }

    private func tile(_ title: String, _ value: String, _ sub: String, _ level: Level?, _ tab: Tab) -> some View {
        Button { store.tab = tab } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let level { Circle().fill(level.color).frame(width: 7, height: 7).accessibilityLabel(level.word) }
                }
                Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit()
                Text(sub).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: Conteúdo

    @ViewBuilder private var content: some View {
        if let id = store.selected, let g = store.groups.first(where: { $0.id == id }) { detail(g) }
        else if store.tab == .heavy { summary }
        else if store.tab == .browsers { browserList }
        else if store.tab == .ai { aiList }
        else if let m = store.tab.metric { ranking(m) }
    }

    private func scroll<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ScrollView { LazyVStack(alignment: .leading, spacing: 0) { c() }.padding(.vertical, 4) }
    }
    private func note(_ t: String) -> some View {
        Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var summary: some View {
        scroll {
            if !store.ready { note("Medindo…") }
            else if store.findings.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.green)
                    Text("Nada pesado agora").font(.headline)
                    Text("Nenhum app passou dos limites de CPU, memória ou disco.").font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.top, 80)
            }
            else {
                ForEach(store.findings) { f in
                    Button {
                        if let g = f.group { store.selected = g.id } else if let t = f.tab { store.tab = t }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: f.level.symbol).foregroundStyle(f.level.color).frame(width: 18)
                                .accessibilityLabel(f.level.word)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.title).fontWeight(.medium)
                                Text(f.text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            if f.group != nil || f.tab != nil { chevron }
                        }.padding(.horizontal, 14).padding(.vertical, 7).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
    private var chevron: some View { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }

    @ViewBuilder private func ranking(_ m: Metric) -> some View {
        let rows = store.top(m), peak = max(rows.first?.value(m) ?? 1, m == .cpu ? 100 : 1)
        scroll {
            switch m {
            case .cpu: note("100% equivale a um núcleo inteiro. Um app pode passar disso.")
            case .memory: note("Nos processos do sistema o valor é aproximado e pode ser menor que o real.")
            case .disk: note("Agora: leitura \(bytes(store.stats.diskRead))/s, escrita \(bytes(store.stats.diskWrite))/s. O macOS só informa o disco por app para os seus processos.")
            case .files: note("Arquivos abertos pelos seus processos. Clique num app para ver quais são.")
            default: EmptyView()
            }
            if !(m == .network ? store.netReady : store.ready) { note("Medindo…") }
            else if rows.isEmpty { note("Nenhuma atividade agora.") }
            else { ForEach(rows) { row($0, m, peak) } }
        }
    }

    private func row(_ g: AppGroup, _ m: Metric, _ peak: Double) -> some View {
        Button { store.selected = g.id } label: {
            HStack(spacing: 9) {
                icon(g.id, g.isApp)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(g.name).lineLimit(1)
                        if g.pids.count > 1 { Text("\(g.pids.count) processos").font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength: 4)
                        Text(format(g, m)).monospacedDigit()
                    }
                    GeometryReader { r in
                        Capsule().fill(m == .files ? Color.secondary : g.level(m, ram: store.stats.memTotal).color)
                            .frame(width: max(3, r.size.width * min(1, g.value(m) / peak)))
                    }.frame(height: 3)
                }
                chevron
            }.padding(.horizontal, 14).padding(.vertical, 5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func format(_ g: AppGroup, _ m: Metric) -> String {
        switch m {
        case .cpu: return percent(g.cpu)
        case .memory: return bytes(g.mem)
        case .disk: return bytes(g.disk) + "/s"
        case .network: return bytes(g.net) + "/s"
        case .files: return "\(g.files)"
        }
    }

    @ViewBuilder private func icon(_ path: String, _ app: Bool) -> some View {
        if app { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22) }
        else { Image(systemName: "gearshape").foregroundStyle(.secondary).frame(width: 22, height: 22) }
    }

    // MARK: Navegadores

    private var browserList: some View {
        let sorted = store.browsers.sorted { (store.usage(of: $0)?.mem ?? 0) > (store.usage(of: $1)?.mem ?? 0) }
        return scroll {
            ForEach(sorted) { b in
                let u = store.usage(of: b)
                HStack(alignment: .top, spacing: 10) {
                    icon(b.id, true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(b.name).fontWeight(.medium)
                            Text(b.version).font(.caption).foregroundStyle(.secondary)
                        }
                        Label(b.status.1, systemImage: b.status.0.symbol).font(.callout)
                            .symbolRenderingMode(.palette).foregroundStyle(.primary, b.status.0.color)
                        if let i = b.idle { Text("Está \(i). Se não precisa dele, vale remover.").font(.callout).foregroundStyle(.secondary) }
                        if let u {
                            Text("\(bytes(u.mem)) de memória · \(percent(u.cpu)) de CPU · \(u.pids.count) processos")
                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        } else { Text("Fechado").font(.callout).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 4)
                    if u != nil { Button("Detalhes") { store.selected = b.id }.controlSize(.small) }
                    else { Button("Mostrar no Finder") { reveal(b.id) }.controlSize(.small) }
                }.padding(.horizontal, 14).padding(.vertical, 8)
                Divider().padding(.leading, 46)
            }
            HStack(spacing: 8) {
                Button(store.checking ? "Consultando…" : "Comparar com a versão atual") { store.checkOnline() }.disabled(store.checking)
                Text(store.checkNote ?? "Consulta o Google e a Mozilla. Só acontece se você clicar.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(14)
        }
    }

    // MARK: IA

    private var aiList: some View {
        scroll {
            if let ai = store.ai {
                let ram = store.stats.memTotal
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude: \(bytes(ai.claudeMem)), \(percent(ai.claudeMem / ram * 100)) da memória").font(.headline).monospacedDigit()
                    Text("App, sessões e tudo que cada sessão abriu (MCP, terminal, builds).").font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 14).padding(.vertical, 8)
                if let d = ai.desktop {
                    aiRow("Claude Desktop", "\(d.count) processos", d.cpu, d.mem, ram)
                }
                section("Sessões do Claude Code (\(ai.sessions.count))")
                if ai.sessions.isEmpty { note("Nenhuma sessão aberta.") }
                ForEach(ai.sessions) { s in
                    aiRow(s.name, about(s), s.cpu, s.mem, ram)
                        .help(s.folder + (s.children.isEmpty ? "" : "\nAbriu: " + s.children.joined(separator: ", ")))
                }
                if !ai.others.isEmpty {
                    section("Outros apps de IA")
                    ForEach(ai.others) { g in aiRow(g.name, "\(g.pids.count) \(g.pids.count == 1 ? "processo" : "processos")", g.cpu, g.mem, ram) }
                }
                note("IA aberta em aba, como claude.ai, entra na conta do navegador: o macOS não separa por site.")
            } else { note("Medindo…") }
        }
    }

    private func section(_ t: String) -> some View {
        Text(t).font(.callout).fontWeight(.medium).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
    }

    private func about(_ s: AISession) -> String {
        var p: [String] = []
        if let b = s.busy { p.append(b ? "trabalhando" : "parada") }
        if let d = s.started {
            let m = max(0, Int(Date().timeIntervalSince(d) / 60))
            p.append("aberta há " + (m < 60 ? "\(m) min" : m < 2880 ? "\(m / 60) h" : "\(m / 1440) dias"))
        }
        if s.childrenMem > 0 { p.append("\(bytes(s.childrenMem)) em \(s.children.joined(separator: ", "))") }
        return p.joined(separator: " · ")
    }

    private func aiRow(_ name: String, _ sub: String, _ cpu: Double, _ mem: Double, _ ram: Double) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.tail)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 5) {
                    Text(bytes(mem))
                    let l = Level.of(mem / ram, warn: Limits.appMem.warn, bad: Limits.appMem.bad)
                    Circle().fill(l.color).frame(width: 7, height: 7).accessibilityLabel(l.word)
                }
                Text(percent(cpu) + " CPU").font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit().fixedSize()
        }.padding(.horizontal, 14).padding(.vertical, 5)
    }

    private func reveal(_ p: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }

    // MARK: Detalhe

    private func detail(_ g: AppGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { store.selected = nil } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Voltar")
                icon(g.id, g.isApp)
                VStack(alignment: .leading, spacing: 0) {
                    Text(g.name).font(.headline).lineLimit(1)
                    Text(g.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(g.id)
                }
                Spacer()
            }
            Text("\(percent(g.cpu)) de CPU · \(bytes(g.mem)) de memória · disco \(bytes(g.disk))/s · \(g.pids.count) \(g.pids.count == 1 ? "processo" : "processos")")
                .font(.callout).monospacedDigit()
            actions(g)
            Divider()
            if !g.mine {
                Text("O macOS não mostra os arquivos abertos por processos do sistema.").font(.callout).foregroundStyle(.secondary)
            } else if let files = store.files {
                Text("Arquivos abertos (\(files.count))").font(.callout).fontWeight(.medium)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(files, id: \.self) { f in
                            Text((f as NSString).abbreviatingWithTildeInPath).font(.system(size: 11, design: .monospaced))
                                .lineLimit(1).truncationMode(.middle).help(f)
                                .contextMenu { Button("Mostrar no Finder") { reveal(f) } }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text("Lendo arquivos…").font(.callout).foregroundStyle(.secondary) }
        }.padding(14)
    }

    @ViewBuilder private func actions(_ g: AppGroup) -> some View {
        if let m = store.message {
            HStack {
                Text(m).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Forçar…") { store.message = nil; store.confirm = true }.controlSize(.small)
            }
        } else if let force = store.confirm {
            VStack(alignment: .leading, spacing: 6) {
                Text(force ? "Forçar \(g.name) a fechar? O que não foi salvo será perdido."
                           : g.name == "Claude Code" ? "Encerrar todas as sessões do Claude Code? O que estiver rodando para na hora."
                           : "Encerrar \(g.name)?").font(.callout)
                HStack {
                    Button("Cancelar") { store.confirm = nil }
                    Button(force ? "Forçar encerramento" : "Encerrar") { store.doQuit(g, force: force) }.tint(.red)
                }.controlSize(.small)
            }
        } else if g.canQuit {
            HStack {
                Button("Encerrar…") { store.confirm = false }
                Button("Mostrar no Finder") { reveal(g.id) }
            }.controlSize(.small)
        } else {
            Text("Faz parte do macOS ou é de outro usuário: o Pharolite só mostra.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Rodapé

    private var footer: some View {
        HStack {
            Text("Pharolite usa \(percent(store.selfUse.cpu)) de CPU e \(bytes(store.selfUse.mem))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Link("por Bruno Paixao", destination: URL(string: "https://github.com/BrunoAzionGit")!)
                .font(.caption).help("github.com/BrunoAzionGit")
            Menu {
                Toggle("Mostrar cor na barra", isOn: Binding(get: { bar.showColor }, set: { bar.showColor = $0 }))
                Toggle("Abrir ao iniciar o Mac", isOn: Binding(get: { bar.openAtLogin }, set: { bar.openAtLogin = $0 }))
                Divider()
                Button("Sair do Pharolite") { NSApp.terminate(nil) }
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Ajustes")
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }
}
