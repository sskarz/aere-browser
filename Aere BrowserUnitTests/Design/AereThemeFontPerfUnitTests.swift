@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n8) `AereTheme.nsBodyFont` / `nsTitleFont` run on every layout pass of the AppKit chrome. Calls them 20,000
/// times across the sizes and weights the chrome uses, checks each answer is the font today's code builds, and prints
/// `PERF-FONT` lines. Uses only APIs main has too, so the same file times main and a branch.
@MainActor
final class AereThemeFontPerfUnitTests: AereUnitTestCase {
    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static let sizes: [CGFloat] = [10.5, 11, 12, 13, 15]
    private static let weights: [NSFont.Weight] = [.regular, .medium, .semibold]

    /// Today's code, copied: the reference every answer must equal.
    private static func referenceBody(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    private static func referenceTitle(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        var descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    func testFontsAreTodaysFontsAndQuick() {
        // Same answers as today's code, for every size and weight, called twice (the second call may be cached).
        for size in Self.sizes {
            for weight in Self.weights {
                for _ in 0..<2 {
                    let body = AereTheme.nsBodyFont(size: size, weight: weight)
                    let refBody = Self.referenceBody(size: size, weight: weight)
                    XCTAssertEqual(body.fontName, refBody.fontName, "body \(size) \(weight.rawValue)")
                    XCTAssertEqual(body.pointSize, refBody.pointSize, "body \(size) \(weight.rawValue)")
                    let title = AereTheme.nsTitleFont(size: size, weight: weight)
                    let refTitle = Self.referenceTitle(size: size, weight: weight)
                    XCTAssertEqual(title.fontName, refTitle.fontName, "title \(size) \(weight.rawValue)")
                    XCTAssertEqual(title.pointSize, refTitle.pointSize, "title \(size) \(weight.rawValue)")
                    XCTAssertEqual(title.fontDescriptor.symbolicTraits.contains(.italic),
                                   refTitle.fontDescriptor.symbolicTraits.contains(.italic))
                }
            }
        }
        // Default weights too.
        XCTAssertEqual(AereTheme.nsBodyFont(size: 13).fontName, Self.referenceBody(size: 13, weight: .regular).fontName)
        XCTAssertEqual(AereTheme.nsTitleFont(size: 13).fontName, Self.referenceTitle(size: 13, weight: .bold).fontName)

        let calls = 20_000
        var bodyMs: [Double] = [], titleMs: [Double] = [], referenceMs: [Double] = []
        var sink: CGFloat = 0
        for _ in 0..<7 {
            bodyMs.append(perfMs {
                for i in 0..<calls {
                    sink += AereTheme.nsBodyFont(size: Self.sizes[i % 5], weight: Self.weights[i % 3]).pointSize
                }
            })
            titleMs.append(perfMs {
                for i in 0..<calls {
                    sink += AereTheme.nsTitleFont(size: Self.sizes[i % 5], weight: Self.weights[i % 3]).pointSize
                }
            })
            referenceMs.append(perfMs {
                for i in 0..<calls {
                    sink += Self.referenceBody(size: Self.sizes[i % 5], weight: Self.weights[i % 3]).pointSize
                }
            })
        }
        XCTAssertGreaterThan(sink, 0)
        print("PERF-FONT nsBodyFont x20000: median \(String(format: "%.3f", perfMedian(bodyMs))) ms")
        print("PERF-FONT nsTitleFont x20000: median \(String(format: "%.3f", perfMedian(titleMs))) ms")
        print("PERF-FONT reference body build x20000 (control): median \(String(format: "%.3f", perfMedian(referenceMs))) ms")
    }
}
