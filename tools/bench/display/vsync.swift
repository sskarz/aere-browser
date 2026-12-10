import CoreVideo
import CoreGraphics
import Foundation
var link: CVDisplayLink?
CVDisplayLinkCreateWithCGDisplay(CGMainDisplayID(), &link)
var count = 0
CVDisplayLinkSetOutputHandler(link!) { _, _, _, _, _ in count += 1; return kCVReturnSuccess }
CVDisplayLinkStart(link!)
Thread.sleep(forTimeInterval: 2.0)
let actual = CVDisplayLinkGetActualOutputVideoRefreshPeriod(link!)
let nominal = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link!)
CVDisplayLinkStop(link!)
print(String(format: "callbacks/s %.1f  actual %.2f Hz  nominal %.2f Hz", Double(count) / 2.0, actual > 0 ? 1 / actual : 0,
             nominal.timeValue > 0 ? Double(nominal.timeScale) / Double(nominal.timeValue) : 0))
