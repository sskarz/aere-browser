import CoreGraphics
import Foundation
let d = CGMainDisplayID()
let cur = CGDisplayCopyDisplayMode(d)!
print("current:", cur.width, "x", cur.height, "px", cur.pixelWidth, "x", cur.pixelHeight, "hz", cur.refreshRate, "id", cur.ioDisplayModeID)
let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
for m in (CGDisplayCopyAllDisplayModes(d, opts) as! [CGDisplayMode]) where m.width == cur.width && m.height == cur.height {
    print("mode:", m.width, "x", m.height, "px", m.pixelWidth, "x", m.pixelHeight, "hz", m.refreshRate, "id", m.ioDisplayModeID, "usable", m.isUsableForDesktopGUI())
}
