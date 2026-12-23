import AppKit

#if DEV
if CommandLine.arguments.contains("--sleep") { sleep(20); exit(0) }
#endif

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
#if DEV
runDevTool()
#endif
// Uma cópia só na barra.
if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { exit(0) }
let controller = BarController()
app.run()
