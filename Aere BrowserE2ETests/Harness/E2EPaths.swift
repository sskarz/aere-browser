@testable import Aere_Browser
import Foundation

/// (#180) Paths a test run writes outside its own `/tmp/aere-uitest-<uuid>/` session folder, made per slot so
/// parallel runs (`tools/e2e.sh --slot N`, bundle id `com.sanskarthapa.Aere-Browser.dev.slotN`) never share them.
/// The default slot keeps the documented names.
nonisolated enum E2EPaths {
    /// `slot2`, or nil in the default slot.
    static var slot: String? { AereBuildIdentity.current.slot }

    /// `/tmp/aere-e2e-snapshots/` (default slot) or `/tmp/aere-e2e-snapshots-slot2/`.
    static var snapshotDirectory: URL {
        URL(fileURLWithPath: "/tmp/aere-e2e-snapshots" + (slot.map { "-\($0)" } ?? ""), isDirectory: true)
    }

    /// `onboarding-demo.mp4` (default slot) or `onboarding-demo-slot2.mp4`, under the worktree's `dist/`.
    static var demoVideoName: String { "onboarding-demo" + (slot.map { "-\($0)" } ?? "") + ".mp4" }
}
