@testable import Aere_Browser
import Foundation

/// The static test hooks the Space swipe / switch tests set. Every scenario of `SpaceSwipeE2ETests` / `SpaceSwitchE2ETests` starts
/// from `apply(_:)` (all hooks at their defaults, plus the set its old class's setUp used), and tearDown calls `resetAll()`.
enum SwipeHooks {
    /// `plain`: no hooks (what the bare test host does); `slide`: the held Space-slide clock; `slideSidebar`: also the held
    /// sidebar-collapse clock; `slideWarming`: the held slide clock with neighbour warming on.
    case plain, slide, slideSidebar, slideWarming

    @MainActor static func resetAll() {
        SpaceSlideController.animationOverride = nil
        SpaceSlideController.holdsClock = false
        SpaceWarming.enabledUnderTests = false
        SpaceWarming.preparesPreviewsUnderTests = false
        SpaceWarming.previewPrepareDelay = 0.3
        BrowserRootView.sidebarAnimationOverride = nil
        BrowserRootView.holdsTransitionClock = false
        AereMotion.durationOverride = nil
        AereMotion.holdsClock = false
        AereSettings.shared.setSidebarOnRight(false)
        (AereAppController.shared.memoryPressure.source as? SimulatedMemoryPressureSource)?.simulate(.normal)
    }

    @MainActor static func apply(_ hooks: SwipeHooks) {
        resetAll()
        guard hooks != .plain else { return }
        SpaceSlideController.animationOverride = 0.4
        SpaceSlideController.holdsClock = true
        switch hooks {
        case .slideSidebar:
            BrowserRootView.sidebarAnimationOverride = 0.4
            BrowserRootView.holdsTransitionClock = true
        case .slideWarming:
            SpaceWarming.enabledUnderTests = true
        default: break
        }
    }
}
