// usage: sethz <hz>   — sets the main display to the mode with the same size and that refresh rate, for this login session only.
import CoreGraphics
import Foundation
guard CommandLine.arguments.count == 2, let want = Double(CommandLine.arguments[1]) else { print("usage: sethz <hz>"); exit(2) }
let d = CGMainDisplayID()
let cur = CGDisplayCopyDisplayMode(d)!
let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
let modes = CGDisplayCopyAllDisplayModes(d, opts) as! [CGDisplayMode]
guard let m = modes.first(where: { $0.width == cur.width && $0.height == cur.height && $0.pixelWidth == cur.pixelWidth
    && abs($0.refreshRate - want) < 0.01 && $0.isUsableForDesktopGUI() }) else { print("no \(want) Hz mode at this size"); exit(1) }
var cfg: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&cfg) == .success else { print("begin failed"); exit(1) }
CGConfigureDisplayWithDisplayMode(cfg, d, m, nil)
let r = CGCompleteDisplayConfiguration(cfg, .forSession)
let now = CGDisplayCopyDisplayMode(d)!
print("result \(r.rawValue); now \(now.width)x\(now.height) at \(now.refreshRate) Hz (mode \(now.ioDisplayModeID))")
exit(r == .success ? 0 : 1)
