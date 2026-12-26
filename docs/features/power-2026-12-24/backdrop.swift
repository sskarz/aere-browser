// A plain, still window behind the browser under test and in front of everything else, so that other apps' windows cost nothing
// while they are covered. Without it an open Aere window and a "working" spinner kept WindowServer at 140 to 180 CPU ms a second,
// with it 8 to 34. It takes no focus and no clicks, leaves the menu bar free and never closes by itself.
//
//   swiftc -O backdrop.swift -o /tmp/aere-bench/backdrop
//   /tmp/aere-bench/backdrop &        (stop it with `kill $!` when the runs are over)
import AppKit

let tested: Set<String> = [
    "com.sanskarthapa.Aere-Browser.dev.bench", "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "app.zen-browser.zen",
    "net.imput.helium", "com.ardia.browser", "company.thebrowser.dia", "at.studio.AsideBrowser",
]
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.screens[0].frame
let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: screen.width, height: screen.height - 30),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.level = .normal
window.isFloatingPanel = false
window.hidesOnDeactivate = false
window.isOpaque = true
window.backgroundColor = .gray
window.ignoresMouseEvents = true
window.hasShadow = false
window.title = "power test backdrop"

/// Right behind the tested browser's rearmost normal window, or in front of everything while none is open.
func place() {
    let pids = Set(NSWorkspace.shared.runningApplications.filter { tested.contains($0.bundleIdentifier ?? "") }.map { Int($0.processIdentifier) })
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let theirs = list.filter { pids.contains($0["kCGWindowOwnerPID"] as? Int ?? 0) && ($0["kCGWindowLayer"] as? Int) == 0 }
    if let last = theirs.last?["kCGWindowNumber"] as? Int {
        window.order(.below, relativeTo: last)
    } else {
        window.orderFrontRegardless()
    }
}

place()
for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
    NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { place() }
    }
}
app.run()
