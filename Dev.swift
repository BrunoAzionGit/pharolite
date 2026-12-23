import SwiftUI

/// Ferramentas de conferência. Não entram no app final.
func runDevTool() {
    let a = CommandLine.arguments
    func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
    if a.contains("--snapshot") {
        let s = SystemSampler(window: 1), p = ProcessSampler()
        _ = s.sample(rates: true); _ = p.sample(network: true)
        Thread.sleep(forTimeInterval: 4)
        let st = s.sample(rates: true), g = p.sample(network: true, files: true)
        print("cpu \(percent(st.cpu * 100)) mem \(bytes(st.memUsed)) swap \(bytes(st.swapUsed)) pressão \(st.pressure) livre \(bytes(st.diskFree)) nível \(st.level)")
        print("disco r \(bytes(st.diskRead)) w \(bytes(st.diskWrite)) rede in \(bytes(st.netIn)) out \(bytes(st.netOut))")
        for m in Metric.allCases {
            print("— \(m)")
            for x in g.sorted(by: { $0.value(m) > $1.value(m) }).prefix(6) {
                print("  \(x.name) n=\(x.pids.count) cpu=\(percent(x.cpu)) mem=\(bytes(x.mem)) disk=\(bytes(x.disk))/s net=\(bytes(x.net))/s files=\(x.files) quit=\(x.canQuit)")
            }
        }
        let ai = AI.usage(p.procs, g)
        print("— ia claude=\(bytes(ai.claudeMem)) desktop=\(ai.desktop.map { bytes($0.mem) } ?? "-") outros=\(ai.others.map(\.name))")
        for s in ai.sessions { print("  \(s.id) \(s.name) | \(s.folder) busy=\(s.busy as Any) own=\(bytes(s.own)) filhos=\(bytes(s.childrenMem)) \(s.children)") }
        for b in Browsers.installed() { print(b.id, b.version, b.signed as Any, b.lastUsed as Any, b.status, b.idle ?? "") }
        exit(0)
    }
    if let i = a.firstIndex(of: "--render") {
        let dir = a[i + 1], store = Store(), bar = BarController()
        let win = NSWindow(contentRect: .init(origin: .init(x: -5000, y: -5000), size: Panel.size), styleMask: .borderless, backing: .buffered, defer: false)
        let v = NSHostingView(rootView: Panel(store: store, bar: bar).background(Color(nsColor: .windowBackgroundColor)))
        win.contentView = v; win.orderFrontRegardless()
        store.start(); pump(6)
        func shot(_ n: String) {
            v.layoutSubtreeIfNeeded()
            let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: r)
            try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(n).png"))
        }
        for (dark, t) in [(false, Tab.heavy), (false, .memory), (true, .cpu), (true, .browsers), (false, .network), (false, .ai)] {
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            store.tab = t; pump(t == .network ? 7 : 1.5); shot("\(t)")
        }
        store.checkOnline(); store.tab = .browsers; pump(5); shot("browsers-online")
        store.tab = .files; pump(1)
        store.selected = store.groups.filter(\.canQuit).max { $0.mem < $1.mem }?.id; pump(1.5); shot("detail")
        store.confirm = false; pump(0.5); shot("confirm")
        exit(0)
    }
    if let i = a.firstIndex(of: "--quit-test") {      // encerra uma cópia descartável deste binário
        for force in [false, true] {
            let c = Process(); c.executableURL = URL(fileURLWithPath: a[i + 1]); c.arguments = ["--sleep"]
            try! c.run(); Thread.sleep(forTimeInterval: 1)
            let g = ProcessSampler().sample(network: false).first { $0.pids.contains(c.processIdentifier) }!
            let n = quit(g, force: force); c.waitUntilExit()
            print("force=\(force) enviados=\(n) sinal=\(c.terminationStatus)")
        }
        let sys = ProcessSampler().sample(network: false).first { $0.name == "WindowServer" }!
        print("WindowServer enviados=\(quit(sys, force: true))")
        exit(0)
    }
    if let i = a.firstIndex(of: "--panel") {          // abre e fecha o painel de verdade
        func me() -> (Double, Double) {
            var r = rusage_info_v4()
            _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
            var u = rusage(), k = rusage(); getrusage(RUSAGE_SELF, &u); getrusage(RUSAGE_CHILDREN, &k)
            func s(_ x: rusage) -> Double { Double(x.ru_utime.tv_sec + x.ru_stime.tv_sec) + Double(x.ru_utime.tv_usec + x.ru_stime.tv_usec) / 1e6 }
            return (s(u) + s(k), Double(r.ri_phys_footprint))
        }
        func phase(_ n: String, _ t: Double) {
            let c = me().0; pump(t); let e = me()
            print(n, "cpu", percent((e.0 - c) / t * 100), "mem", bytes(e.1))
        }
        app.finishLaunching()
        let bar = BarController(); pump(2)
        func shot(_ v: NSView, _ n: String) {
            let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: r)
            try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[i + 1] + "/\(n).png"))
        }
        if let t = Tab.allCases.first(where: { a.last == $0.rawValue }) { bar.toggle(); bar.store!.tab = t; pump(3); phase("aberto em \(t)", 12); exit(0) }
        phase("fechado", 10); shot(bar.item.button!, "bar"); print(bar.item.button!.toolTip ?? "")
        bar.toggle(); pump(3); phase("aberto", 10)
        print("visível", bar.popover?.isShown ?? false)
        if let v = bar.popover?.contentViewController?.view { shot(v, "popover") }
        // Ciclos no loop de eventos real, como no app.
        final class Weak { weak var s: Store?; init(_ s: Store?) { self.s = s } }
        var refs = [Weak(bar.store)], n = 0
        bar.toggle()
        let t = Timer(timeInterval: 2.2, repeats: true) { _ in
            n += 1
            if n % 2 == 0 { print("ciclo", n / 2, bytes(me().1), "vivos", refs.filter { $0.s != nil }.count) }
            if n == 14 { exit(0) }
            bar.toggle()
            if let s = bar.store { refs.append(Weak(s)) }
        }
        RunLoop.main.add(t, forMode: .common)
        app.run()
        exit(0)
    }
    if let i = a.firstIndex(of: "--bar") {            // os quatro estados do ícone, em barra clara e escura
        let img = NSImage(size: .init(width: 160, height: 60), flipped: false) { _ in
            for (row, bg) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.15, alpha: 1)].enumerated() {
                bg.setFill(); NSRect(x: 0, y: row * 30, width: 160, height: 30).fill()
                for (k, l) in [Level.ok, .warn, .bad, nil].enumerated() {
                    let m = BarController.icon(l)!
                    m.draw(in: .init(x: 12 + CGFloat(k) * 38, y: CGFloat(row) * 30 + 15 - m.size.height / 2, width: m.size.width, height: m.size.height))
                }
            }
            return true
        }
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        img.draw(in: .init(x: 0, y: 0, width: 640, height: 240))
        try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[i + 1]))
        exit(0)
    }
    if let i = a.firstIndex(of: "--icon") {
        let img = NSImage(size: .init(width: 1024, height: 1024), flipped: false) { _ in
            NSColor(white: 0.13, alpha: 1).setFill()
            NSBezierPath(roundedRect: .init(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
            for (k, c) in [NSColor.systemGreen, .systemYellow, .systemRed].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: .init(x: 412, y: 172 + k * 240, width: 200, height: 200)).fill()
            }
            return true
        }
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[i + 1]))
        exit(0)
    }
}
