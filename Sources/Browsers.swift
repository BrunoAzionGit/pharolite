import AppKit
import Security

struct Browser: Identifiable {
    let id: String              // caminho
    let bundleID: String, name: String, version: String
    let signed: Date?           // quando o fabricante assinou esta versão
    let lastUsed: Date?
    let withSystem: Bool        // Safari: atualiza junto com o macOS
    var latest: String?         // preenchido só se o usuário pedir a consulta

    var major: Int { Int(version.split(separator: ".").first ?? "") ?? 0 }
    private func days(_ d: Date) -> Int { Int(Date().timeIntervalSince(d) / 86400) }

    /// Situação da versão, em palavras.
    var status: (Level, String) {
        if let l = latest, let m = Int(l.split(separator: ".").first ?? "") {
            let behind = m - major
            if behind > 0 {
                return (behind >= 3 ? .bad : .warn, "\(behind) \(behind == 1 ? "versão" : "versões") atrás (atual: \(l))")
            }
            if version.compare(l, options: .numeric) == .orderedAscending { return (.warn, "Falta a correção \(l)") }
            return (.ok, "Na versão atual")
        }
        if withSystem { return (.ok, "Atualiza com o macOS") }
        guard let s = signed else { return (.warn, "Sem assinatura do fabricante: não se atualiza sozinho") }
        let d = days(s)
        if d >= Limits.browserAgeDays.bad { return (.bad, "Obsoleto: versão de \(d) dias atrás") }
        if d >= Limits.browserAgeDays.warn { return (.warn, "Versão de \(d) dias atrás") }
        return (.ok, "Versão recente (\(d) dias)")
    }
    var idle: String? {
        guard let u = lastUsed, days(u) >= Limits.browserIdleDays else { return nil }
        return "sem uso há \(days(u)) dias"
    }
}

enum Browsers {
    static let known: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.google.chrome.for.testing", "org.chromium.Chromium",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev",
        "com.brave.Browser", "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser", "company.thebrowser.dia", "ai.perplexity.comet", "com.openai.atlas",
        "org.torproject.torbrowser", "com.duckduckgo.macos.browser", "com.kagi.kagimacOS",
        "app.zen-browser.zen", "net.waterfox.waterfox", "ru.yandex.desktop.yandex-browser",
    ]

    static func installed() -> [Browser] {
        let ws = NSWorkspace.shared
        let urls = Set(known.flatMap { ws.urlsForApplications(withBundleIdentifier: $0) }.map { $0.resolvingSymlinksInPath() })
        return urls.compactMap { url -> Browser? in
            guard !url.path.hasPrefix("/Volumes/"), !url.path.contains("/.Trash/"),
                  let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                  let bid = info["CFBundleIdentifier"] as? String else { return nil }
            let md = MDItemCreateWithURL(nil, url as CFURL)
            return Browser(id: url.path, bundleID: bid, name: url.deletingPathExtension().lastPathComponent,
                           version: info["CFBundleShortVersionString"] as? String ?? "?",
                           signed: signedDate(url),
                           lastUsed: md.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date },
                           withSystem: bid == "com.apple.Safari")
        }.sorted { $0.name < $1.name }
    }

    private static func signedDate(_ url: URL) -> Date? {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTimestamp as String] as? Date
    }

    /// Consulta só o Google e a Mozilla, e só quando o usuário clica. Não envia nada da máquina.
    static func latestVersions(_ done: @escaping ([String: String]) -> Void) {
        let session = URLSession(configuration: .ephemeral)
        let group = DispatchGroup(), lock = NSLock()
        var out: [String: String] = [:]
        func get(_ url: String, _ bid: String, _ pick: @escaping (Any) -> String?) {
            group.enter()
            var req = URLRequest(url: URL(string: url)!, timeoutInterval: 10)
            req.setValue("version-check", forHTTPHeaderField: "User-Agent")
            session.dataTask(with: req) { d, _, _ in
                if let d, let j = try? JSONSerialization.jsonObject(with: d), let v = pick(j) {
                    lock.lock(); out[bid] = v; lock.unlock()
                }
                group.leave()
            }.resume()
        }
        get("https://versionhistory.googleapis.com/v1/chrome/platforms/mac_arm64/channels/stable/versions?pageSize=1",
            "com.google.Chrome") { (($0 as? [String: Any])?["versions"] as? [[String: Any]])?.first?["version"] as? String }
        get("https://product-details.mozilla.org/1.0/firefox_versions.json", "org.mozilla.firefox") {
            ($0 as? [String: Any])?["LATEST_FIREFOX_VERSION"] as? String
        }
        group.notify(queue: .main) { session.finishTasksAndInvalidate(); done(out) }
    }
}
