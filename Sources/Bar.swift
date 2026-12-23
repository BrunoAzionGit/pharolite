import SwiftUI
import ServiceManagement

/// Ícone da barra. Com a cor ligada, lê só os totais do kernel a cada 5 s.
/// Com a cor desligada, nada roda enquanto o painel está fechado.
final class BarController: NSObject, ObservableObject, NSPopoverDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let queue = DispatchQueue(label: "pharolite.barra", qos: .utility)
    private var timer: DispatchSourceTimer?
    private(set) var popover: NSPopover?
    private(set) var store: Store?
    private var shown: Level?

    @Published var showColor: Bool = UserDefaults.standard.object(forKey: "showColor") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showColor, forKey: "showColor"); restart() }
    }
    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { NSSound.beep() }
        }
    }

    override init() {
        super.init()
        item.button?.target = self
        item.button?.action = #selector(toggle)
        restart()
    }

    private func restart() {
        timer?.cancel(); timer = nil; shown = nil
        item.button?.image = Self.icon(nil)
        item.button?.toolTip = "Pharolite"
        guard showColor else { return }
        let sampler = SystemSampler(window: 3)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 5, leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            let s = sampler.sample(rates: false)
            DispatchQueue.main.async { self?.show(s) }
        }
        t.resume()
        timer = t
    }

    private func show(_ s: SystemStats) {
        guard showColor, s.level != shown else { return }
        shown = s.level
        item.button?.image = Self.icon(s.level)
        var why: [String] = []
        if s.cpuLevel != .ok { why.append("CPU alta") }
        if s.pressure != .ok { why.append("falta memória") }
        if s.diskLevel != .ok { why.append("disco quase cheio") }
        item.button?.toolTip = "Pharolite: " + (why.isEmpty ? "tudo bem" : why.joined(separator: ", "))
        item.button?.setAccessibilityLabel(item.button?.toolTip)
    }

    /// O ponteiro também muda de posição, para quem não distingue bem as cores.
    static func icon(_ l: Level?) -> NSImage? {
        let name = l == .bad ? "gauge.with.dots.needle.100percent"
            : l == .warn ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent"
        let size = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Pharolite")?.withSymbolConfiguration(size)
        guard let l else { img?.isTemplate = true; return img }
        let c: NSColor = l == .bad ? .systemRed : l == .warn ? .systemYellow : .systemGreen
        let out = img?.withSymbolConfiguration(size.applying(.init(paletteColors: [c])))
        out?.isTemplate = false
        return out
    }

    @objc func toggle() {
        if let p = popover { p.performClose(nil); return }
        guard let b = item.button else { return }
        let s = Store(), p = NSPopover()
        p.behavior = .transient
        p.delegate = self
        p.contentSize = Panel.size
        p.contentViewController = NSHostingController(rootView: Panel(store: s, bar: self))
        store = s; popover = p
        s.start()
        p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        p.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ n: Notification) {
        store?.stop()
        popover?.contentViewController = nil
        store = nil; popover = nil
        // Devolve ao sistema a memória que o painel usou.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) }
    }
}
